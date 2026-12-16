import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { lwAuth, LwError, NoCredentials, CredentialsRefused } from "./session";
import { ACCOUNTS_KEY } from "./crypto";
import { requireMember } from "./access";
import { credentialsMarked } from "./fights";
import { roundsOf, quotaRefusal, modeName } from "./aiTournament";

/**
 * Classements du tournoi d'IA de Leek Wars, gardés semaine après semaine pour en suivre l'évolution (vue « Évolution » de
 * l'onglet « Tournois ») :
 * - `aiTournamentResults/{fermier}-{manche}-{nuit}` : la ligne de notre compte dans le classement d'une nuit classée (rang,
 *   participants, combats, victoires, nuls, défaites, score, talent, opérations, IA inscrite) ; `absent: true` quand le compte
 *   n'y figure pas. Lue dans `ai-tournament/results/<manche>/<nuit>/<page>` (20 lignes par page, pages lues jusqu'à trouver nos
 *   comptes) : aucun `fight/get`, donc rien du quota de lecture des combats. Une nuit classée est définitive : jamais relue ;
 * - `aiTournamentGeneral/{fermier}-{semaine}` : classement général de la semaine (points et place par manche, total, rang quand
 *   Leek Wars le rend : 20 premiers ou `me`) ;
 * - `aiTournamentMeta/{uid}.results` : semaines connues (`weeks`), ids sans semaine (`none`), dernier relevé.
 * Fonctions pures testées par `test/aiTournamentResults.test.js`.
 */

const BUDGET_MS = 30_000;
/** Pages de classement lues au plus par nuit (20 lignes par page : 400 participants). */
const MAX_PAGES = 20;
const PAGE_SIZE = 20;
/** Pause après un refus de débit de Leek Wars. */
const QUOTA_PAUSE_MS = 10 * 60_000;
/** Id de semaine le plus grand accepté de Leek Wars (les ids sont descendus un à un). */
const MAX_WEEK_ID = 5000;

const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);
const int = (v: unknown): number | null => (Number.isInteger(v) ? (v as number) : null);

/** Ligne d'un classement de nuit, bornée aux champs gardés ; null si ce n'est pas une ligne de fermier classé. */
export function rowOf(e: any): Record<string, any> | null {
  const farmer = int(e?.farmer), position = int(e?.position);
  if (farmer == null || position == null || position <= 0) return null;
  return {
    farmerId: farmer, position, fights: int(e.fights), wins: int(e.wins), draws: int(e.draws), losses: int(e.losses),
    score: num(e.score), talent: num(e.talent), ops: num(e.ops), ai: typeof e.ai === "string" ? e.ai.slice(0, 80) : null,
  };
}

/** Lignes de nos comptes dans une page de classement (`results` et `me`), par fermier. */
export function oursIn(payload: any, farmers: Set<number>): Map<number, Record<string, any>> {
  const found = new Map<number, Record<string, any>>();
  const list = [...(Array.isArray(payload?.results) ? payload.results : []), payload?.me];
  for (const e of list) {
    const row = rowOf(e);
    if (row && farmers.has(row.farmerId) && !found.has(row.farmerId)) found.set(row.farmerId, row);
  }
  return found;
}

/** Page suivante à lire : non si tous nos comptes sont trouvés, si la page est courte (dernière) ou au plafond de pages. */
export function nextPage(page: number, payload: any, missing: number): boolean {
  const n = Array.isArray(payload?.results) ? payload.results.length : 0;
  const total = int(payload?.total);
  return missing > 0 && n >= PAGE_SIZE && page < MAX_PAGES && (total == null || page * PAGE_SIZE < total);
}

/**
 * Classement général d'un compte pour une semaine : la ligne de Leek Wars quand il la rend (`general.results` ou `general.me`),
 * sinon les points recalculés depuis les places finales (points d'une manche = participants - place + 1, vérifié sur les lignes
 * publiées), sans rang. `finals` : par numéro de manche (1 à 6), place et participants de la nuit finale.
 */
export function generalOf(general: any, farmerId: number, finals: Record<string, { position: number; participants: number | null }>): Record<string, any> | null {
  const list = [...(Array.isArray(general?.results) ? general.results : []), general?.me];
  const line = list.find((e: any) => int(e?.farmer) === farmerId && int(e?.position) != null);
  const places: Record<string, number> = {}, points: Record<string, number> = {};
  if (line) {
    // Leek Wars numérote les manches de 0 à 5 dans `points` et `places`.
    for (const [k, v] of Object.entries(line.places ?? {})) if (int(v) != null && /^\d$/.test(k)) places[String(Number(k) + 1)] = v as number;
    for (const [k, v] of Object.entries(line.points ?? {})) if (num(v) != null && /^\d$/.test(k)) points[String(Number(k) + 1)] = v as number;
    return { position: line.position, total: num(line.total), wins: int(line.wins), places, points, computed: false, ai: typeof line.ai === "string" ? line.ai.slice(0, 80) : null };
  }
  for (const [round, f] of Object.entries(finals)) {
    places[round] = f.position;
    if (f.participants != null) points[round] = f.participants - f.position + 1;
  }
  if (!Object.keys(places).length) return null;
  return { position: null, total: Object.values(points).reduce((a, b) => a + b, 0), wins: Object.values(places).filter((p) => p === 1).length, places, points, computed: true, ai: null };
}

/**
 * Relève les classements du tournoi d'IA pour les comptes de l'appelant, toutes les semaines depuis la première. Rend `nuits`
 * (classements lus pendant cet appel), `lignes` (lignes rangées), `semaines` (semaines connues) et `more` (rappeler pour continuer).
 */
export const syncAiTournamentResults = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 120, memory: "512MiB", maxInstances: 2 }, async (req) =>
  releveClassements(await requireMember(req)));

/** Relevé des classements d'un membre (appel de l'app ou relevé horaire de `tournamentHourly`), `budgetMs` de travail au plus. */
export async function releveClassements(uid: string, budgetMs = BUDGET_MS) {
  const deadline = Date.now() + budgetMs;
  const db = getFirestore();
  const accounts = (await db.collection("accounts").where("ownerUid", "==", uid).get()).docs
    .filter((d) => !credentialsMarked(d.data()))
    .map((d) => ({ farmerId: Number(d.get("farmerId")), name: String(d.get("name") ?? d.id) }))
    .filter((a) => Number.isInteger(a.farmerId));
  if (!accounts.length) throw new HttpsError("failed-precondition", "Aucun compte avec un mot de passe valide : ajoute ou mets à jour un compte.");
  const reader = accounts[0].farmerId;
  const farmers = new Set(accounts.map((a) => a.farmerId));
  const nameOf = new Map(accounts.map((a) => [a.farmerId, a.name]));

  const metaRef = db.doc(`aiTournamentMeta/${uid}`);
  const state = ((await metaRef.get()).get("results") ?? {}) as { weeks?: Record<string, any>; none?: number[]; quotaAt?: number };
  // Refus de débit récent : aucun appel à Leek Wars pendant la pause (un rappel en boucle ne coûte rien au compte).
  if (Date.now() - Number(state.quotaAt ?? 0) < QUOTA_PAUSE_MS) {
    return { nuits: 0, lignes: 0, semaines: Object.keys(state.weeks ?? {}).length, quota: true, erreurs: [], more: false };
  }
  const weeks: Record<string, any> = { ...(state.weeks ?? {}) };
  const none = new Set<number>(Array.isArray(state.none) ? state.none : []);
  let nuits = 0, lignes = 0, more = false, quota = false;
  const erreurs: string[] = [];
  const save = () => metaRef.set({ ownerUid: uid, results: { weeks, none: [...none].sort((a, b) => a - b), at: FieldValue.serverTimestamp(), ...(quota ? { quotaAt: Date.now() } : {}) } }, { merge: true });
  const refused = (e: any) => {
    if (e instanceof NoCredentials || e instanceof CredentialsRefused) throw new HttpsError("failed-precondition", e.message);
    if (quotaRefusal(e)) {
      quota = true;
      return;
    }
    console.error("Classements du tournoi d'IA : lecture refusée", e?.message ?? e);
    throw new HttpsError("unavailable", `Leek Wars ne rend pas le classement du tournoi d'IA (${e?.code ?? e?.message ?? e}).`);
  };

  try {
    // 1. Semaines : la dernière, puis chaque id en descendant (ils ne se suivent pas : 1, 2, 8, 14) ; une semaine finie et
    //    entièrement rangée (`done`) ou un id sans semaine ne sont jamais redemandés.
    let latest: any;
    try {
      latest = await lwAuth<any>(reader, "GET", "ai-tournament/get-week/0/0");
    } catch (e: any) {
      refused(e);
      return { nuits, lignes, semaines: Object.keys(weeks).length, quota, erreurs, more: false };
    }
    const latestId = int(latest?.tournament?.id);
    if (latestId == null || latestId < 1 || latestId > MAX_WEEK_ID) throw new HttpsError("unavailable", "Leek Wars ne rend pas le tournoi d'IA.");
    weeks: for (let id = latestId; id > 0; id--) {
      if (none.has(id) || weeks[String(id)]?.done) continue;
      if (Date.now() > deadline) {
        more = true;
        break;
      }
      let got: any = id === latestId ? latest : null;
      if (!got) {
        try {
          got = await lwAuth<any>(reader, "GET", `ai-tournament/get-week/${id}/0`);
        } catch (e: any) {
          if (e instanceof LwError && /no_such/.test(e.code)) {
            none.add(id); // no_such_tournament
            continue;
          }
          refused(e);
          break;
        }
      }
      const t = got?.tournament;
      const rounds = roundsOf(got);
      // Réponse partielle : semaine laissée pour le prochain relevé (seul `no_such_tournament` l'écarte pour de bon).
      if (int(t?.id) !== id || !rounds.length) continue;
      const week = typeof t.week === "string" ? t.week.slice(0, 10) : rounds[0].week;
      const participants: Record<number, number | null> = Object.fromEntries((got.tournaments as any[]).map((r) => [r.id, int(r.participants)]));
      let complete = t.finished === true;
      // 2. Nuits classées de chaque manche : pages du classement lues jusqu'à trouver nos comptes.
      for (const r of rounds) {
        if (r.ranked < 4) complete = false;
        for (let night = 1; night <= Math.min(4, r.ranked); night++) {
          const refs = accounts.map((a) => db.doc(`aiTournamentResults/${a.farmerId}-${r.id}-${night}`));
          const existing = await db.getAll(...refs, { fieldMask: ["ownerUid"] });
          const missing = new Set(accounts.filter((_, i) => existing[i].get("ownerUid") !== uid).map((a) => a.farmerId));
          if (!missing.size) continue;
          if (Date.now() > deadline) {
            more = true;
            complete = false;
            break weeks;
          }
          const found = new Map<number, Record<string, any>>();
          let total: number | null = null, reliability: number | null = null, read = 0;
          try {
            for (let page = 1; ; page++) {
              read = page;
              const payload = await lwAuth<any>(reader, "GET", `ai-tournament/results/${r.id}/${night}/${page}`);
              total = int(payload?.total) ?? total;
              reliability = num(payload?.reliability) ?? reliability;
              for (const [f, row] of oursIn(payload, missing)) if (!found.has(f)) found.set(f, row);
              if (!nextPage(page, payload, missing.size - found.size)) break;
            }
          } catch (e: any) {
            complete = false;
            refused(e);
            break weeks;
          }
          // Classement plus long que les pages lues : un compte non trouvé n'est pas dit absent, la nuit sera relue.
          const whole = total != null && read * PAGE_SIZE >= total;
          const batch = db.batch();
          for (const farmerId of missing) {
            const row = found.get(farmerId);
            if (!row && !whole) {
              complete = false;
              continue;
            }
            batch.set(db.doc(`aiTournamentResults/${farmerId}-${r.id}-${night}`), {
              ownerUid: uid, farmerId, farmerName: nameOf.get(farmerId) ?? null,
              weekId: id, week, roundId: r.id, round: r.round, mode: r.mode, modeName: modeName(r.mode), night, final: night === 4,
              date: r.nights[String(night)] || null, participants: total ?? participants[r.id] ?? null, reliability,
              ...(row ? { ...row, absent: false } : { position: null, absent: true }),
              readAt: FieldValue.serverTimestamp(),
            });
            if (row) lignes++;
          }
          await batch.commit();
          nuits++;
        }
      }
      // 3. Classement général de la semaine, par compte, réécrit tant que la semaine n'est pas finie.
      const finalDocs = (await db.collection("aiTournamentResults").where("ownerUid", "==", uid).where("weekId", "==", id).get()).docs
        .map((d) => d.data()).filter((d) => d.final && !d.absent && int(d.round) != null);
      for (const a of accounts) {
        const finals = Object.fromEntries(finalDocs.filter((d) => d.farmerId === a.farmerId)
          .map((d) => [String(d.round), { position: d.position as number, participants: int(d.participants) }]));
        const g = generalOf(got.general, a.farmerId, finals);
        if (!g) continue;
        // Points recalculés : seuls places et points sont posés, le rang général vient de la synchro des comptes
        // (`ai_tournament_history` de `farmer/get`, voir classicTournaments.ts) et n'est pas écrasé.
        const { places, points, ...line } = g;
        await db.doc(`aiTournamentGeneral/${a.farmerId}-${id}`).set({
          ownerUid: uid, farmerId: a.farmerId, farmerName: a.name, weekId: id, week, finished: t.finished === true, places, points,
          ...(g.computed ? {} : { ...line, participants: int(got.general?.total) }), readAt: FieldValue.serverTimestamp(),
        }, { merge: true });
      }
      weeks[String(id)] = { week, finished: t.finished === true, done: complete };
    }
  } finally {
    await save();
  }
  return { nuits, lignes, semaines: Object.keys(weeks).length, quota, erreurs, more: more && !quota };
}
