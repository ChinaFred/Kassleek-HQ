import { onSchedule } from "firebase-functions/v2/scheduler";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue, Timestamp } from "firebase-admin/firestore";
import { lwAuth, LwError, NoCredentials, CredentialsRefused } from "./session";
import { ACCOUNTS_KEY } from "./crypto";
import { requireMember, ownedDoc } from "./access";
import { readPublications, DEFAULT_REPO, LEEKWARS_GITHUB_TOKEN } from "./github";
import { summarizeFight, refreshPending, withXp } from "./fights";
import { loadCostOf, safeIndicators } from "./analysis";
import { saveFightRaw, saveLogsRaw, saveTestRaw, unpack, loadRaw, loadRawFight } from "./rawStore";
import type { CostOf } from "./indicators";
import { fileEntries, importPublications, publicationsOf } from "./deployVersions";

/**
 * Archivage des combats par HQ (remplace `Garden.py archive` et l'archive Git `LWGarden/Data/fights`) : toutes les deux
 * heures, pour chaque compte de l'administrateur (`config/admin`, comme Garden ; un compte dont Leek Wars refuse le mot
 * de passe est mis de côté jusqu'à sa mise à jour), lit l'historique (`history/get-farmer-history`, session du compte), puis range le
 * détail et le journal de l'IA des combats qui manquent (`fightRaw`) et leur résumé (`fights`). Règles reprises de
 * `LWGarden/src/FightArchive.py` : 30 combats demandés à Leek Wars au plus par compte et par passage ; journal pas encore prêt
 * (combat de moins de 10 min) : résumé rangé, journal seul retenté au passage suivant (au plus une fois par minute, hors du
 * plafond des 30) ; journal refusé abandonné après 3
 * passages, comme un détail illisible ; arrêt du compte après 3 refus de session de suite. Le même travail, à la demande et pour les comptes de l'appelant,
 * est le relevé unique `syncFights` (combats en attente lancés depuis l'app, puis historique).
 * Combats de test : l'historique de Leek Wars ne les liste pas. Ceux que HQ joue sont rangés à la volée (`testFights.ts`) ; ceux
 * joués avant ce rangement sont rattrapés ici (`archiveTestFights`), marqués `test: true` dans `fightRaw`.
 * Fonctions pures testées par `test/archive.test.js`.
 */

const MAX_NEW = 30;
const MAX_401 = 3;
const LOGS_NOT_READY_S = 600;
const FINISHED = 2;
/** Passages où le journal (ou le détail) d'un combat est refusé avant de ne plus le demander. */
const MAX_LOGS_FAILURES = 3;
/** Délai avant de redemander un journal pas encore prêt. */
const LOGS_RETRY_MS = 60_000;

/**
 * Sort d'un combat de l'historique d'après son état rangé (`fightRaw`) pour le fermier `farmerId` : `skip` journal déjà
 * rangé ou abandonné ; `wait` journal pas encore prêt, redemandé après `logsRetryAt` ; `retry` détail rangé, journal à
 * redemander ; `new` combat à ranger (détail absent). Seuls les `new` comptent dans le plafond et dans `more`.
 */
export function historyStep(raw: { hasFight: boolean; logsFarmers?: unknown; failures?: unknown; retryAt?: unknown }, farmerId: number, now: number): "skip" | "wait" | "retry" | "new" {
  if ((Array.isArray(raw.logsFarmers) && raw.logsFarmers.includes(farmerId)) || Number(raw.failures ?? 0) >= MAX_LOGS_FAILURES) return "skip";
  if (Number(raw.retryAt ?? 0) > now) return "wait";
  return raw.hasFight ? "retry" : "new";
}

/** Identifiants des combats d'une réponse de `history/get-farmer-history`, du plus récent au plus ancien. */
export function historyIds(payload: any): number[] {
  const list = Array.isArray(payload) ? payload : Array.isArray(payload?.fights) ? payload.fights : [];
  const ids = list.map((e: any) => Number(typeof e === "object" && e ? e.id : e)).filter((n: number) => Number.isInteger(n) && n > 0);
  return [...new Set<number>(ids)].sort((a, b) => b - a);
}

/** Publication du dépôt d'IA. `build` : 46.1 → 1 (profils ou répliques seuls) ; `former_number` : numéro d'avant un rangement (47 → 46.1). */
export type Publication = {
  account: string; id: string; commit: string; number?: number | null; build?: number | null; former_number?: number | null;
  subject?: string; message?: string; published_at: number;
};

const versionLine = (p: Publication) => (p.message ?? "").split("\n").find((l) => l.startsWith("Version:"))?.slice(8).trim() || null;
const versionOf = (p: Publication, from: "journal" | "publication") => ({
  commit: p.commit.slice(0, 7), number: Number.isSafeInteger(p.number) ? p.number! : null,
  build: Number.isSafeInteger(p.build) && p.build! > 0 ? p.build! : 0, subject: p.subject ?? null,
  version: versionLine(p), publishedAt: p.published_at, from,
});
/**
 * Version calculée `next` gardée à la place de celle rangée (`storedFrom` : son `from`) ? Non si la version rangée vient d'un
 * journal et que la nouvelle n'en vient pas : une déduction par les publications ne remplace jamais une version lue.
 */
export const replacesVersion = (storedFrom: unknown, next: { from: string } | null): boolean =>
  storedFrom !== "journal" || next?.from === "journal";

/**
 * Ligne de version écrite par l'IA au début du combat : « Version : 9 (38834d2) — titre », « Version : 46.1 (fa3187a) — titre »
 * (build) ou « Version : de569fe — titre ».
 */
const LOG_VERSION = /^Version : (?:(\d{1,6})(?:\.(\d{1,6}))? \()?([0-9a-f]{7,40})\)? — (.*)$/;

/**
 * Version d'IA d'un combat. D'abord la ligne « Version : » écrite par l'IA dans son journal : elle fait foi, complétée par la
 * publication de ce commit si elle est connue. Sinon, la dernière publication du compte qui précède le combat (règle de Garden),
 * sinon la dernière publication tous comptes ; null avant toute publication. `from` dit la source.
 */
export function fightVersion(logs: any, pubs: Publication[], account: string, date: number) {
  for (const farmer of Object.values(logs ?? {}) as any[]) {
    for (const entries of Object.values(farmer ?? {}) as any[]) {
      for (const e of Array.isArray(entries) ? entries : []) {
        const m = LOG_VERSION.exec(String(e?.[2] ?? ""));
        if (!m) continue;
        // La publication de ce commit fait foi pour le numéro (rangement 47 → 46.1 fait après coup).
        const p = pubs.find((x) => x.commit.startsWith(m[3]));
        if (p) return versionOf(p, "journal");
        return {
          commit: m[3].slice(0, 7), number: m[1] ? Number(m[1]) : null, build: m[2] ? Number(m[2]) : 0, subject: null,
          version: m[4].trim().slice(0, 300) || null, publishedAt: null, from: "journal" as const,
        };
      }
    }
  }
  let own: Publication | null = null, any: Publication | null = null;
  for (const p of [...pubs].sort((a, b) => a.published_at - b.published_at)) {
    if (p.published_at > date) break;
    any = p;
    if (p.account === account) own = p;
  }
  const p = own ?? any;
  return p ? versionOf(p, "publication") : null;
}

type Account = { farmerId: number; name: string; ownerUid: string };
/**
 * Bilan d'un passage sur l'historique d'un compte. `updated` : combats nouvellement rangés ou passés à terminé (un combat déjà
 * rangé dont on retente le journal ne compte pas) ; `running` : pas encore terminés ; `notReady` : rangés sans journal, pas
 * encore prêt ; `more` : passage coupé par le plafond `maxWork` ou le délai alors qu'il reste des combats nouveaux à ranger.
 */
type Stats = {
  listed: number; updated: number; running: number; notReady: number; skipped: number; errors: number;
  interrupted: boolean; more: boolean;
};

async function archiveAccount(acc: Account, ours: Set<number>, pubs: Publication[], costOf: CostOf, maxWork = MAX_NEW, deadline = Infinity): Promise<Stats> {
  const db = getFirestore();
  const stats: Stats = { listed: 0, updated: 0, running: 0, notReady: 0, skipped: 0, errors: 0, interrupted: false, more: false };
  const ids = historyIds(await lwAuth(acc.farmerId, "GET", `history/get-farmer-history/${acc.farmerId}`));
  stats.listed = ids.length;
  let refused = 0;
  // Combats nouveaux demandés à Leek Wars pendant ce passage, bornés par `maxWork` ; journaux redemandés, bornés à part.
  let fresh = 0;
  let retried = 0;
  const late = () => Date.now() >= deadline;
  // Une fois le plafond ou le délai atteint, la lecture continue (Firestore seul) jusqu'au premier combat nouveau : `more`.
  chunks: for (let i = 0; i < ids.length; i += 50) {
    const chunk = ids.slice(i, i + 50);
    const raws = await db.getAll(...chunk.map((id) => db.doc(`fightRaw/${id}`)));
    for (const [k, id] of chunk.entries()) {
      if (stats.interrupted) break chunks;
      const stored = raws[k].get("fight");
      const step = historyStep({
        hasFight: !!stored, logsFarmers: raws[k].get("logsFarmers"), failures: raws[k].get(`logsFailures.${acc.farmerId}`),
        retryAt: raws[k].get(`logsRetryAt.${acc.farmerId}`),
      }, acc.farmerId, Date.now());
      if (step === "skip") {
        stats.skipped++;
        continue;
      }
      if (step === "wait") {
        stats.notReady++;
        continue;
      }
      if (step === "retry") {
        if (late() || retried >= maxWork) continue;
        retried++;
      } else {
        if (late() || fresh >= maxWork) {
          stats.more = true;
          break chunks;
        }
        fresh++;
      }
      try {
        // Détail déjà rangé (combat vu par un autre compte, ou rangé sans son journal) : réutilisé sans le redemander.
        // Sinon, session du compte, comme Garden : sans elle, Leek Wars refuse certains combats (409 fight_with_secret_trophy).
        // Détail refusé : compté comme un journal refusé, abandonné après MAX_LOGS_FAILURES passages.
        const f = stored ? unpack<any>(stored) : await lwAuth<any>(acc.farmerId, "GET", `fight/get/${id}`, undefined, { relogin: false })
          .catch(async (e: any) => {
            if (!(e instanceof NoCredentials || e instanceof CredentialsRefused)) {
              await db.doc(`fightRaw/${id}`).set({ logsFailures: { [acc.farmerId]: FieldValue.increment(1) } }, { merge: true });
            }
            throw e;
          });
        if (f?.status !== FINISHED) {
          stats.running++;
          continue;
        }
        let logs: any = null;
        let notReady = false;
        try {
          logs = await lwAuth(acc.farmerId, "GET", `fight/get-logs/${id}`, undefined, { relogin: false });
          refused = 0;
        } catch (e: any) {
          // Identifiants absents ou refusés : compte arrêté (marqué par l'appelant), pas un échec du combat.
          if (e instanceof NoCredentials || e instanceof CredentialsRefused) throw e;
          const status = e instanceof LwError ? e.status : null;
          const age = Date.now() / 1000 - Number(f.date ?? 0);
          if (status != null && [401, 403, 404].includes(status) && age < LOGS_NOT_READY_S) {
            // Journal pas encore prêt : le résumé est rangé quand même, seul le journal est retenté, pas avant LOGS_RETRY_MS.
            notReady = true;
            await db.doc(`fightRaw/${id}`).set({ logsRetryAt: { [acc.farmerId]: Date.now() + LOGS_RETRY_MS } }, { merge: true });
          } else {
            if (status === 401 && ++refused >= MAX_401) stats.interrupted = true;
            // Journal refusé : retenté aux passages suivants, puis abandonné (combat trop ancien, purgé).
            await db.doc(`fightRaw/${id}`).set({ logsFailures: { [acc.farmerId]: FieldValue.increment(1) } }, { merge: true });
            console.error(`Archivage : journal du combat ${id} (${acc.name}) illisible`, e?.message ?? e);
          }
        }
        if (!stored) await saveFightRaw(f, "archive-hq");
        if (logs) await saveLogsRaw(id, acc.farmerId, logs, "archive-hq");
        // Résumé du combat pour l'app ; un combat déjà attribué à un autre utilisateur garde son propriétaire.
        const ref = db.doc(`fights/${id}`);
        const existing = await ref.get();
        const owner = existing.get("ownerUid");
        if (!owner || owner === acc.ownerUid) {
          const s = summarizeFight(f, ours);
          if (s.us.length) {
            // Version : la ligne « Version : » du journal fait foi ; sans elle (pas de journal, ou journal sans la ligne), une
            // version déjà tirée d'un journal reste (`replacesVersion`). Le rapport tour par tour (`analyzeDoc`) lira le
            // journal rangé ici dès qu'il arrive.
            const version = fightVersion(logs, pubs, acc.name, Number(f.date ?? 0));
            await ref.set({
              ...s, status: "done", archived: true, ownerUid: acc.ownerUid,
              farmerId: existing.get("farmerId") ?? acc.farmerId,
              ...(replacesVersion(existing.get("aiVersion.from"), version) ? { aiVersion: version } : {}),
              ...(existing.get("indicators") ? {} : { indicators: safeIndicators(f, s.usNames, costOf) }),
              ...(existing.exists ? {} : { source: "archive" }),
            }, { merge: true });
            if (existing.get("status") !== "done") stats.updated++;
          }
        }
        if (notReady) stats.notReady++;
      } catch (e: any) {
        // Identifiants absents ou refusés : plus aucune connexion pour ce compte, l'appelant le marque.
        if (e instanceof NoCredentials || e instanceof CredentialsRefused) throw e;
        stats.errors++;
        if (e instanceof LwError && e.status === 401 && ++refused >= MAX_401) stats.interrupted = true;
        console.error(`Archivage : combat ${id} (${acc.name}) non rangé`, e?.message ?? e);
      }
    }
  }
  return stats;
}

/** Combats de test rattrapés par passage, et essais avant d'abandonner un combat dont Leek Wars ne rend plus le détail. */
const MAX_TEST_CATCH_UP = 30;
const MAX_TEST_FAILURES = 3;

/** Combats de test à rattraper : ceux sans `raw` « ok », pas encore abandonnés, les plus récents d'abord, `max` au plus. */
export function testFightsToCatchUp(docs: { id: string; raw?: unknown; rawFailures?: unknown; farmerId?: unknown }[], max = MAX_TEST_CATCH_UP) {
  return docs
    .filter((d) => d.raw !== "ok" && Number(d.rawFailures ?? 0) < MAX_TEST_FAILURES && Number.isInteger(Number(d.farmerId)) && Number(d.farmerId) > 0 && Number(d.id) > 0)
    .sort((a, b) => Number(b.id) - Number(a.id))
    .slice(0, max);
}

/**
 * Rattrape les combats de test de l'administrateur joués par HQ dont le détail n'est pas rangé (joués avant ce rangement, ou
 * rangement en échec) : détail et journal relus sur Leek Wars avec la session du compte, rangés dans `fightRaw` marqués comme
 * test. Un journal que Leek Wars ne rend plus compte comme un échec ; au 3e, le combat garde son détail seul (« sans-journal »)
 * et n'est plus redemandé. Rend le nombre de combats rangés.
 */
export async function archiveTestFights(adminUid: string): Promise<number> {
  const db = getFirestore();
  const snap = await db.collection("testFights").where("ownerUid", "==", adminUid).select("raw", "rawFailures", "farmerId", "seriesId", "aiVersion").get();
  const todo = testFightsToCatchUp(snap.docs.map((d) => ({ id: d.id, raw: d.get("raw"), rawFailures: d.get("rawFailures"), farmerId: d.get("farmerId") })));
  let saved = 0;
  for (const t of todo) {
    const id = Number(t.id);
    const farmerId = Number(t.farmerId);
    const doc = snap.docs.find((d) => d.id === t.id)!;
    try {
      const fight = await lwAuth<any>(farmerId, "GET", `fight/get/${id}`, undefined, { relogin: false });
      if (fight?.status !== FINISHED) throw new Error("combat non terminé");
      let logs: unknown = null;
      try {
        logs = await lwAuth(farmerId, "GET", `fight/get-logs/${id}`, undefined, { relogin: false });
      } catch (e: any) {
        console.error(`Archivage : journal du combat de test ${id} illisible`, e?.message ?? e);
      }
      const mark = { ownerUid: adminUid, farmerId, seriesId: doc.get("seriesId") ?? null, aiVersion: doc.get("aiVersion") ?? null };
      const raw = await saveTestRaw(fight, logs, mark, "archive-hq-test");
      const failures = Number(t.rawFailures ?? 0) + (raw === "ok" ? 0 : 1);
      // Sans journal : redemandé aux passages suivants, puis gardé avec son détail seul.
      await doc.ref.update({ ...(raw ? { raw } : {}), ...(raw === "ok" ? {} : { rawFailures: failures }) });
      if (raw) saved++;
    } catch (e: any) {
      await doc.ref.update({ rawFailures: FieldValue.increment(1) }).catch(() => undefined);
      console.error(`Archivage : combat de test ${id} non rangé`, e?.message ?? e);
      if (e instanceof NoCredentials || e instanceof CredentialsRefused) break;
    }
  }
  return saved;
}

/** Archive les combats des comptes de l'administrateur ; un compte en échec n'arrête pas les autres. */
export async function archiveAll() {
  const db = getFirestore();
  const adminUid = (await db.doc("config/admin").get()).get("uid");
  if (typeof adminUid !== "string") {
    console.error("Archivage impossible : administrateur inconnu (config/admin), relancer le workflow de déploiement");
    return;
  }
  const docs = (await db.collection("accounts").where("ownerUid", "==", adminUid).get()).docs;
  const accounts = docs.filter((d) => !d.get("credentialsRefusedAt")).map((d) => d.data() as Account)
    .filter((a) => Number.isInteger(a.farmerId));
  const ours = new Set(docs.map((d) => Number(d.get("farmerId"))));
  await refreshPublications(adminUid);
  const pubs = await publicationsOf(adminUid);
  const costOf = await loadCostOf();
  for (const acc of accounts) {
    try {
      const s = await archiveAccount(acc, ours, pubs, costOf);
      console.log(`Archivage ${acc.name} : ${JSON.stringify(s)}`);
      await db.doc(`accounts/${acc.farmerId}`).set({ archivedAt: FieldValue.serverTimestamp(), archiveStats: s }, { merge: true });
    } catch (e: any) {
      // Compte sans identifiants : rien à archiver, sans bruit.
      if (e instanceof NoCredentials) continue;
      // Mot de passe refusé : compte mis de côté jusqu'à sa mise à jour (`sync.ts` efface la marque), sans reconnexion à chaque passage.
      if (e instanceof CredentialsRefused) {
        await db.doc(`accounts/${acc.farmerId}`).set({ credentialsRefusedAt: FieldValue.serverTimestamp() }, { merge: true });
      }
      console.error(`Archivage ${acc.name} impossible`, e?.message ?? e);
    }
  }
  try {
    console.log(`Archivage : ${await archiveTestFights(adminUid)} combats de test rangés`);
  } catch (e: any) {
    console.error("Archivage des combats de test impossible", e?.message ?? e);
  }
  const names = new Map(docs.map((d) => [Number(d.get("farmerId")), String(d.get("name"))]));
  console.log(`Archivage : ${await repairVersions(adminUid, pubs, names)} versions de combat revues`);
  try {
    console.log(`Archivage : XP et bonus de talent repris sur ${await backfillXp()} combats`);
  } catch (e: any) {
    console.error("Archivage : reprise de l'XP impossible", e?.message ?? e);
  }
}

/**
 * Reprise des combats rangés avant que le résumé porte l'XP (`xpBonus` absent) : gains relus dans le détail déjà rangé
 * (`fightRaw`), sans aucun appel à Leek Wars (quota de lecture des combats). 300 combats par passage ; tous les combats sont lus
 * (champ `xpBonus` seul) tant que la reprise n'est pas finie, puis plus rien (`config/xpBackfill.done`).
 */
export async function backfillXp(max = MAX_REPAIR): Promise<number> {
  const db = getFirestore();
  const mark = db.doc("config/xpBackfill");
  if ((await mark.get()).get("done")) return 0;
  const snap = await db.collection("fights").where("status", "==", "done").select("xpBonus").get();
  const todo = snap.docs.filter((d) => d.get("xpBonus") === undefined);
  let changed = 0;
  for (const d of todo.slice(0, max)) {
    try {
      const f = await loadRawFight(Number(d.id));
      // Détail absent (combat purgé avant son rangement) : marqué null pour ne plus ressortir.
      if (!f?.report) { await d.ref.update({ xpBonus: null }); continue; }
      const full = await d.ref.get();
      await d.ref.update({
        xpBonus: typeof f.report.bonus === "number" ? f.report.bonus : null,
        us: withXp(full.get("us") ?? [], f), them: withXp(full.get("them") ?? [], f),
      });
      changed++;
    } catch (e: any) {
      console.error(`Archivage : XP du combat ${d.id} non reprise`, e?.message ?? e);
    }
  }
  if (todo.length <= max) await mark.set({ done: true, at: Date.now() });
  return changed;
}

/**
 * Relevé à la demande (`syncFights`, et avant une analyse) : 20 combats demandés à Leek Wars au plus par compte, 40 s au plus
 * pour tous les comptes ; historique relu au plus une fois par 3 minutes et par compte (bridage).
 */
const SYNC_WORK = 20;
const SYNC_MS = 40_000;
const SYNC_EVERY_MS = 3 * 60_000;

/**
 * Bilan d'un relevé, contrat lu par l'app. `listed` : combats vus dans l'historique et combats en attente relus ; `updated` :
 * nouvellement rangés ou passés à terminé ; `running` : pas encore terminés ; `notReady` : terminés, rangés sans journal (pas
 * encore prêt) ; `more` : il reste du travail (plafond de temps ou de nombre), l'app rappelle ; `throttled` : historique non
 * relu, un relevé du même compte date de moins de 3 minutes ; `lastSyncAt` (ms) : dernier relevé effectif, le plus ancien des
 * comptes demandés (null : un compte jamais relevé) ; `error` : ce qui a échoué, en clair.
 */
export type SyncResult = {
  listed: number; updated: number; running: number; notReady: number; more: boolean; throttled: boolean;
  lastSyncAt: number | null; error: string | null;
};

const millis = (t: any): number | null => {
  const m = t?.toMillis?.();
  return typeof m === "number" ? m : null;
};

/** Dernier relevé effectif d'un compte : relevé à la demande (`fightsSyncedAt`) ou passage planifié (`archivedAt`). */
const lastSyncOf = (d: FirebaseFirestore.DocumentSnapshot): number | null => {
  const at = [millis(d.get("fightsSyncedAt")), millis(d.get("archivedAt"))].filter((x): x is number => x != null);
  return at.length ? Math.max(...at) : null;
};

const joinErrors = (a: string | null, b: string) => (a ? `${a} ${b}` : b);

type Shared = { ours: Set<number>; pubs: Publication[]; costOf: CostOf };

/**
 * Relevé d'un compte de l'appelant : d'abord ses combats lancés depuis l'app et en attente (`refreshPending`, jamais bridé :
 * peu de requêtes, l'app suit leur fin), puis son historique (`archiveAccount`), bridé. La réservation `catchUpAt` empêche
 * deux relevés simultanés de ranger deux fois les mêmes combats ; elle est rendue après un échec ou un passage incomplet
 * (`more`), pour que l'app puisse rappeler tout de suite. Ne lève jamais.
 */
async function syncAccount(uid: string, doc: FirebaseFirestore.DocumentSnapshot, deadline: number, shared: () => Promise<Shared>): Promise<SyncResult> {
  const db = getFirestore();
  const ref = doc.ref;
  const farmerId = Number(doc.get("farmerId") ?? doc.id);
  const out: SyncResult = { listed: 0, updated: 0, running: 0, notReady: 0, more: false, throttled: false, lastSyncAt: lastSyncOf(doc), error: null };
  if (!doc.exists || doc.get("ownerUid") !== uid) return { ...out, error: "Compte du poireau inconnu." };
  try {
    const p = await refreshPending(uid, deadline, farmerId);
    out.listed += p.listed;
    out.updated += p.done;
    out.running += p.running;
    out.more ||= p.more;
  } catch (e: any) {
    console.error(`Relevé : combats en attente du compte ${farmerId} non relus`, e?.message ?? e);
    out.error = "Combats lancés depuis l'app non relus.";
  }
  if (doc.get("credentialsRefusedAt")) {
    return { ...out, error: joinErrors(out.error, "Leek Wars refuse le mot de passe de ce compte : mets-le à jour pour récupérer ses derniers combats.") };
  }
  try {
    const go = await db.runTransaction(async (t) => {
      const at = millis((await t.get(ref)).get("catchUpAt")) ?? 0;
      if (Date.now() - at < SYNC_EVERY_MS) return false;
      t.update(ref, { catchUpAt: Timestamp.now() });
      return true;
    });
    if (!go) return { ...out, throttled: true };
  } catch (e: any) {
    console.error(`Relevé du compte ${farmerId} : réservation impossible`, e?.message ?? e);
    return { ...out, error: joinErrors(out.error, "Historique des combats non relu : réessaie.") };
  }
  try {
    const { ours, pubs, costOf } = await shared();
    const s = await archiveAccount(doc.data() as Account, ours, pubs, costOf, SYNC_WORK, deadline);
    console.log(`Relevé ${doc.get("name")} : ${JSON.stringify(s)}`);
    out.listed += s.listed;
    out.updated += s.updated;
    out.running += s.running;
    out.notReady += s.notReady;
    out.more ||= s.more;
    if (s.errors) out.error = joinErrors(out.error, `${s.errors} combat(s) illisible(s) sur Leek Wars.`);
    if (s.interrupted) out.error = joinErrors(out.error, "Leek Wars refuse la session du compte : relevé interrompu.");
    const now = Date.now();
    await ref.set({
      fightsSyncedAt: Timestamp.fromMillis(now), fightsSyncStats: s,
      // Passage incomplet ou interrompu : réservation rendue, l'app peut rappeler sans attendre le bridage.
      ...(s.more || s.interrupted ? { catchUpAt: FieldValue.delete() } : {}),
    }, { merge: true });
    out.lastSyncAt = now;
  } catch (e: any) {
    // Échec : réservation rendue, un nouvel essai n'attend pas 3 minutes.
    await ref.set({
      catchUpAt: FieldValue.delete(),
      ...(e instanceof CredentialsRefused ? { credentialsRefusedAt: FieldValue.serverTimestamp() } : {}),
    }, { merge: true }).catch((w: any) => console.error(`Relevé du compte ${farmerId} : réservation non rendue`, w?.message ?? w));
    console.error(`Relevé du compte ${farmerId} impossible`, e?.message ?? e);
    out.error = joinErrors(out.error, e instanceof NoCredentials || e instanceof CredentialsRefused
      ? String(e.message) : "Leek Wars ne répond pas : historique des combats non relu.");
  }
  return out;
}

/**
 * Relevé des comptes `farmerIds` de l'appelant (propriété vérifiée par compte), l'un après l'autre jusqu'à `deadline` (ms).
 * Bilans additionnés ; `more` si un compte n'a pas été atteint ; `throttled` si tous l'ont été par le bridage. Ne lève jamais.
 */
export async function syncAccounts(uid: string, farmerIds: number[], deadline = Date.now() + SYNC_MS): Promise<SyncResult> {
  const total: SyncResult = { listed: 0, updated: 0, running: 0, notReady: 0, more: false, throttled: false, lastSyncAt: null, error: null };
  try {
    const db = getFirestore();
    const docs = farmerIds.length ? await db.getAll(...farmerIds.map((id) => db.doc(`accounts/${id}`))) : [];
    let cached: Promise<Shared> | null = null;
    // Données communes à tous les comptes, lues une fois et seulement si un historique est relu.
    const shared = () => (cached ??= (async () => {
      const owned = (await db.collection("accounts").where("ownerUid", "==", uid).get()).docs;
      return { ours: new Set(owned.map((d) => Number(d.get("farmerId")))), pubs: await publicationsOf(uid), costOf: await loadCostOf() };
    })());
    const lasts: (number | null)[] = [];
    let throttled = docs.length > 0;
    for (const doc of docs) {
      if (Date.now() >= deadline) {
        // Compte pas atteint : l'app rappelle.
        total.more = true;
        throttled = false;
        lasts.push(lastSyncOf(doc));
        continue;
      }
      const r = await syncAccount(uid, doc, deadline, shared);
      total.listed += r.listed;
      total.updated += r.updated;
      total.running += r.running;
      total.notReady += r.notReady;
      total.more ||= r.more;
      throttled &&= r.throttled;
      lasts.push(r.lastSyncAt);
      if (r.error) total.error = joinErrors(total.error, docs.length > 1 ? `${doc.get("name") ?? doc.id} : ${r.error}` : r.error);
    }
    total.throttled = throttled;
    total.lastSyncAt = lasts.length && lasts.every((x) => x != null) ? Math.min(...(lasts as number[])) : null;
  } catch (e: any) {
    console.error(`Relevé des combats de ${uid} impossible`, e?.message ?? e);
    total.error = joinErrors(total.error, "Relevé des combats impossible : réessaie.");
  }
  return total;
}

/** Comptes visés par un relevé : celui du poireau `leekId`, les comptes `farmerIds`, ou à défaut tous ceux de l'appelant. */
async function requestedAccounts(uid: string, data: any): Promise<number[]> {
  const ids = new Set<number>();
  if (data?.leekId != null) {
    const leek = await ownedDoc(`leeks/${Number(data.leekId)}`, uid, "Poireau inconnu : lance une synchro.");
    ids.add(Number(leek.farmerId));
  }
  if (data?.farmerIds != null) {
    const list = data.farmerIds;
    if (!Array.isArray(list) || list.length > 50 || list.some((x: unknown) => !Number.isSafeInteger(x) || (x as number) <= 0)) {
      throw new HttpsError("invalid-argument", "Comptes invalides.");
    }
    for (const id of list as number[]) {
      await ownedDoc(`accounts/${id}`, uid, "Compte inconnu.");
      ids.add(id);
    }
  }
  if (data?.leekId == null && data?.farmerIds == null) {
    const all = await getFirestore().collection("accounts").where("ownerUid", "==", uid).get();
    for (const d of all.docs) ids.add(Number(d.get("farmerId") ?? d.id));
  }
  return [...ids];
}

/**
 * Relevé unique des combats (`{leekId?, farmerIds?}`, sans argument : tous les comptes de l'appelant) : combats lancés depuis
 * l'app puis historique de chaque compte. Rend un `SyncResult` ; l'app rappelle tant que `more` est vrai.
 */
export const syncFights = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 120, memory: "512MiB" }, async (req) => {
  const uid = await requireMember(req);
  return syncAccounts(uid, await requestedAccounts(uid, req.data));
});

/** Ancienne forme du relevé avant une analyse (`archived`, `pending`), gardée pour l'app, plus le bilan complet. */
export type CatchUp = SyncResult & { archived: number; pending: boolean };

/**
 * Relevé du compte `farmerId` de l'appelant avant une analyse (même chemin que `syncFights`), sauf `skip` : l'app l'a déjà
 * fait. Ne lève jamais : un échec est rendu dans `error`, l'analyse continue sur ce qui est déjà rangé.
 */
export async function catchUpAccount(uid: string, farmerId: number, skip = false): Promise<CatchUp | null> {
  if (skip) return null;
  const s = await syncAccounts(uid, [farmerId]);
  return { ...s, archived: s.updated, pending: s.more };
}

/**
 * Publications du déploiement (`data/publications.json`, avant `LWGarden/Data/publications.json`, du dépôt d'IA de l'administrateur) copiées dans `publications` avant
 * chaque passage : sans elles, une version publiée depuis le dernier import serait inconnue. Import commun à `deployStatus`
 * (`importPublications` : id `{compte}-{id}-{date}`, entrées déjà rangées non doublées). Échec journalisé, passage poursuivi.
 */
async function refreshPublications(adminUid: string) {
  const token = LEEKWARS_GITHUB_TOKEN.value();
  if (!token || token === "absent") return;
  try {
    const raw = await readPublications({ name: DEFAULT_REPO, token });
    await importPublications(adminUid, fileEntries(raw, null).entries);
  } catch (e: any) {
    console.error("Archivage : publications non relues", e?.message ?? e);
  }
}

/** Publications de `uid` (`deployVersions.ts`). */
export { publicationsOf };

/** Combats revus par passage pour corriger leur version (voir `repairVersions`). */
const MAX_REPAIR = 300;

/**
 * Corrige la version des combats de l'administrateur rangés avant que la ligne « Version : » du journal fasse foi (sans `from`),
 * et revoit celles tirées d'une publication pendant 2 jours (une publication peut arriver en retard). 300 combats par passage.
 */
export async function repairVersions(adminUid: string, pubs: Publication[], names: Map<number, string>) {
  const db = getFirestore();
  const since = Date.now() / 1000 - 2 * 86400;
  // Lecture de tous les combats (1 400 lectures) tant que la reprise des anciens n'est pas finie, puis des 2 derniers jours seulement.
  const mark = db.doc("config/versionsRepair");
  const full = !(await mark.get()).get("done");
  const snap = full
    ? await db.collection("fights").where("ownerUid", "==", adminUid).select("aiVersion", "farmerId", "date", "ownerUid").get()
    : await db.collection("fights").where("date", ">=", since).select("aiVersion", "farmerId", "date", "ownerUid").get();
  const all = snap.docs.filter((d) => {
    const from = d.get("aiVersion.from");
    return d.get("ownerUid") === adminUid && (!from || (from === "publication" && Number(d.get("date")) >= since));
  });
  const todo = all.slice(0, MAX_REPAIR);
  if (full && all.length <= MAX_REPAIR) await mark.set({ done: true, at: Date.now() });
  let changed = await renumberVersions(adminUid, pubs);
  for (const d of todo) {
    try {
      const raw = await loadRaw(Number(d.id));
      const v = fightVersion(raw?.logs ?? null, pubs, names.get(Number(d.get("farmerId"))) ?? "", Number(d.get("date") ?? 0));
      await d.ref.update({ aiVersion: v ?? { from: "aucune" } });
      changed++;
    } catch (e: any) {
      console.error(`Archivage : version du combat ${d.id} non corrigée`, e?.message ?? e);
    }
  }
  return changed;
}

/**
 * Combats d'une version rangée avec une autre (`former_number`, ex. 47 → 46.1) : numéro et build repris de la publication de leur
 * commit. Combats de l'administrateur seul (ses publications) ; peu de combats, une fois (ensuite plus aucun ne porte l'ancien numéro). Les jours des statistiques
 * concernés sont remis à recalculer par `markStatsDays`.
 */
export async function renumberVersions(ownerUid: string, pubs: Publication[]): Promise<number> {
  const db = getFirestore();
  let changed = 0;
  const formers = new Map<number, Publication[]>();
  for (const p of pubs) {
    if (!Number.isSafeInteger(p.former_number) || p.former_number === p.number) continue;
    formers.set(p.former_number!, [...(formers.get(p.former_number!) ?? []), p]);
  }
  // 20 numéros rangés par passage au plus, MAX_REPAIR combats chacun : un combat déjà renuméroté ne ressort plus.
  for (const [former, list] of [...formers].slice(-20)) {
    const snap = await db.collection("fights").where("ownerUid", "==", ownerUid).where("aiVersion.number", "==", former)
      .select("aiVersion").limit(MAX_REPAIR).get();
    for (const d of snap.docs) {
      const commit = String(d.get("aiVersion.commit") ?? "");
      const p = list.find((x) => commit.length >= 7 && x.commit.startsWith(commit));
      if (!p || (p.number === former)) continue;
      try {
        await d.ref.update({ aiVersion: { ...d.get("aiVersion"), ...versionOf(p, d.get("aiVersion.from") === "journal" ? "journal" : "publication") } });
        changed++;
      } catch (e: any) {
        console.error(`Archivage : combat ${d.id} non renuméroté (version ${former})`, e?.message ?? e);
      }
    }
  }
  return changed;
}

export const archiveFights = onSchedule(
  { schedule: "every 2 hours", secrets: [ACCOUNTS_KEY, LEEKWARS_GITHUB_TOKEN], timeoutSeconds: 540, memory: "512MiB", retryCount: 0 },
  async () => {
    await archiveAll();
  },
);
