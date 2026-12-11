import { onCall, HttpsError } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { credentialsMarked } from "./fights";
import { FieldValue, getFirestore } from "firebase-admin/firestore";
import { lwGet } from "./leekwars";
import { requireMember, ownedDoc } from "./access";
import { frenchTexts, syncCatalog } from "./sync";
import { ACCOUNTS_KEY } from "./crypto";
import { lwAuth, LwError } from "./session";
import { fightReport, isReportSummary, RawFightLogs, REPORT_VERSION, reportSummary } from "./fightReport";
import { loadRaw, loadRawFight, saveFightRaw, saveLogsRaw } from "./rawStore";
import { catchUpAccount } from "./archive";
import { FIGHT_KINDS, FightKind, selectFights, versionKey } from "./fightSet";
import { BatchStop, BUDGET_MS, DAILY_FIGHTS, LeekWarsGate, LOGS_NOT_READY_S, logsGoneFor, parseFightIds, reportState, reservation } from "./reportBatch";
import {
  aggregate, costOfCatalog, CostOf, FightIndicators, indicatorsOf, INDICATORS_VERSION, lacksShields, withShields,
} from "./indicators";

/** Plafond de combats analysés par appel (et donc de `fight/get` de rattrapage). */
const MAX_FIGHTS = 50;
/** Combats lus pour trouver ceux de la version demandée. */
const SCAN = 500;

/** Délai avant de retenter un combat dont le détail n'a pas pu être lu ou analysé. */
const RETRY_MS = 7 * 24 * 3600 * 1000;

/** Délai avant de relire le journal de l'IA d'un combat après un échec (session refusée, combat purgé). */
export const LOGS_RETRY_MS = 3600 * 1000;

/** Libellé d'une version : « version N (commit) » pour une publication numérotée, sinon le commit court. */
const versionLabel = (v: any): string => {
  if (typeof v?.commit !== "string") return "version inconnue";
  const head = Number.isInteger(v.number) ? `version ${v.number} (${v.commit})` : v.commit;
  return `${head} · ${v.version ?? v.subject ?? ""}`;
};

/**
 * Coûts en PT des objets, par template. Le catalogue écrit avant J8 n'a pas l'index des templates : on le
 * resynchronise une fois (deux lectures publiques).
 */
export async function loadCostOf(): Promise<CostOf> {
  const ref = getFirestore().doc("meta/catalog");
  let cat = (await ref.get()).data();
  if (!cat?.templates) {
    await syncCatalog();
    cat = (await ref.get()).data();
  }
  return costOfCatalog(cat ?? {});
}

/** Indicateurs d'un combat lu par `fight/get`, ou null en cas d'échec (journalisé). */
export function safeIndicators(f: any, names: string[], costOf: CostOf): FightIndicators | null {
  try {
    return indicatorsOf(f, names, costOf);
  } catch (e) {
    console.error(`Indicateurs du combat ${f?.id} incalculables`, e);
    return null;
  }
}

/**
 * Combats d'un poireau pour une version d'IA (clé : le commit), combats de test exclus (`selectFights`) : les 50 plus récents
 * de `wanted`, par défaut de la dernière version connue (les combats lancés depuis l'app n'ont pas de version publiée), de la
 * sorte `kind` (absente : toutes). Rend aussi les versions jouées, de la plus récente à la plus ancienne. Lu par
 * `analyzeFights` et la revue.
 */
export async function versionFights(uid: string, name: string, wanted?: string, kind?: FightKind) {
  const { fights: done, scanFull } = await selectFights(uid, { leekName: name, kind, scan: SCAN });
  if (!done.length) throw new HttpsError("failed-precondition", "Aucun combat terminé pour ce poireau.");
  const versions = new Map<string, { key: string; label: string; count: number }>();
  for (const d of done) {
    const v = d.get("aiVersion");
    const key = versionKey(v);
    const e = versions.get(key) ?? { key, label: versionLabel(v), count: 0 };
    e.count++;
    versions.set(key, e);
  }
  const latestKnown = done.find((d) => versionKey(d.get("aiVersion")) !== "inconnue");
  const version = wanted || versionKey((latestKnown ?? done[0]).get("aiVersion"));
  const picked = done.filter((d) => versionKey(d.get("aiVersion")) === version).slice(0, MAX_FIGHTS);
  if (!picked.length) throw new HttpsError("not-found", "Aucun combat de cette version pour ce poireau.");
  return { version, versionLabel: versionLabel(picked[0].get("aiVersion")), versions: [...versions.values()], picked, scanFull };
}

/**
 * Textes français du rapport d'un combat (`fightReport`) : messages d'erreur du jeu et noms des bulbes. Lus sur GitHub :
 * un appel qui rapporte plusieurs combats les lit une fois.
 */
export async function reportTexts(): Promise<[Record<string, string>, Record<string, string>]> {
  return Promise.all([frenchTexts("leekscript"), frenchTexts("entity")]);
}

/** Indicateurs rangés d'un combat, ou null s'ils manquent ou datent d'un calcul antérieur. */
export const storedIndicators = (d: FirebaseFirestore.DocumentSnapshot): FightIndicators | null => {
  const ind = d.get("indicators");
  return ind?.version === INDICATORS_VERSION ? ind : null;
};

/** Sorte de combat demandée par l'app (`kind`) : solo, farmer ou team ; absente ou inconnue : toutes. */
export const kindParam = (v: unknown): FightKind | undefined => (FIGHT_KINDS.includes(v as FightKind) ? (v as FightKind) : undefined);

/**
 * Indicateurs rangés avant l'ajout des coups et boucliers adverses (`lacksShields`) : ces seuls champs complétés depuis le
 * détail rangé (`fightRaw`), jamais depuis Leek Wars, puis réécrits dans le combat (`withShields` : les autres champs ne
 * bougent pas, aucun jour des statistiques n'est marqué). Détail non rangé : champs à null, écrits pour ne pas relire
 * `fightRaw` à chaque appel. Recalcul en échec (journalisé par `safeIndicators`) ou écriture refusée : indicateurs rangés
 * rendus tels quels, nouvel essai au prochain appel. Au plus les 50 combats d'un appel : pas de rafale, pas de planificateur.
 */
async function completeShields(
  d: FirebaseFirestore.QueryDocumentSnapshot, ind: FightIndicators, name: string, costOf: () => Promise<CostOf>,
): Promise<FightIndicators> {
  try {
    const raw = await loadRawFight(Number(d.id));
    const fresh = raw ? safeIndicators(raw, d.get("usNames") ?? [name], await costOf()) : null;
    if (raw && !fresh) return ind;
    const next = withShields(ind, fresh);
    await d.ref.update({ indicators: next });
    return next;
  } catch (e: any) {
    console.error(`Combat ${d.id} : boucliers adverses non complétés`, e?.message ?? e);
    return ind;
  }
}

/**
 * Indicateurs des combats `docs` d'un poireau : ceux rangés (complétés des boucliers adverses s'ils datent d'avant :
 * `completeShields`), sinon calculés sur le détail rangé (`fightRaw`), ou lu sur
 * Leek Wars avec la session du compte du combat (séquentiel, espacé par `lwAuth`), puis écrits dans le combat. Un échec est
 * noté (`indicatorsFailedAt`) et pas retenté avant RETRY_MS. Lu par l'analyse, la revue et les recommandations (`leekSample.ts`).
 */
export async function fillIndicators(uid: string, docs: FirebaseFirestore.QueryDocumentSnapshot[], name: string, farmerId: number) {
  let costOf: CostOf | null = null;
  let fetched = 0;
  let failed = 0;
  const rows: { d: FirebaseFirestore.QueryDocumentSnapshot; result: string | null; indicators: FightIndicators | null }[] = [];
  for (const d of docs) {
    let ind = storedIndicators(d);
    // Échec récent noté : pas de nouvel appel à leekwars.com avant RETRY_MS (évite de relire en boucle un combat purgé).
    const failedAt: number = d.get("indicatorsFailedAt")?.toMillis?.() ?? 0;
    if (ind && lacksShields(ind)) {
      ind = await completeShields(d, ind, name, async () => (costOf ??= await loadCostOf()));
    } else if (!ind && Date.now() - failedAt < RETRY_MS) {
      failed++;
    } else if (!ind) {
      try {
        costOf ??= await loadCostOf();
        // Détail rangé d'abord ; sinon lu avec la session du compte (certains combats l'exigent), puis rangé.
        let f = (await loadRaw(Number(d.id)))?.fight;
        if (!f) {
          // Session du compte du combat seulement, revérifié : il doit appartenir à l'appelant.
          const fid = Number(d.get("farmerId") ?? farmerId);
          await ownedDoc(`accounts/${fid}`, uid, "Compte du combat inconnu.");
          f = await lwAuth<any>(fid, "GET", `fight/get/${d.id}`, undefined, { relogin: false });
          await saveFightRaw(f, "analyse");
        }
        ind = safeIndicators(f, d.get("usNames") ?? [name], costOf);
        if (ind) {
          await d.ref.update({ indicators: ind, indicatorsFailedAt: FieldValue.delete() });
          fetched++;
        } else {
          failed++;
          await d.ref.update({ indicatorsFailedAt: FieldValue.serverTimestamp() });
        }
      } catch (e: any) {
        failed++;
        console.error(`Combat ${d.id} : détail illisible`, e?.message ?? e);
        await d.ref.update({ indicatorsFailedAt: FieldValue.serverTimestamp() }).catch((w: any) =>
          console.error(`Combat ${d.id} : échec non noté`, w?.message ?? w));
      }
    }
    rows.push({ d, result: d.get("result") ?? null, indicators: ind });
  }
  return { rows, fetched, failed };
}

/**
 * Analyse les 50 derniers combats d'un poireau pour une version d'IA (par défaut la dernière jouée) et une sorte (`kind`,
 * absente : toutes), combats de test exclus. Relève d'abord les combats du compte (`syncFights`), sauf `skipSync: true`
 * (l'app vient de le faire ; `catchUp` vaut alors null). Rattrape les indicateurs manquants (`fillIndicators`), puis rend
 * l'agrégat par résultat. Pas de Claude.
 */
export const analyzeFights = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 300 }, async (req) => {
  const uid = await requireMember(req);
  const leek = await ownedDoc(`leeks/${Number(req.data?.leekId)}`, uid, "Poireau inconnu : lance une synchro.");
  const name = String(leek.name);
  // Combats récents du compte rangés d'abord : l'analyse porte sur les données les plus récentes.
  const catchUp = await catchUpAccount(uid, Number(leek.farmerId), req.data?.skipSync === true);
  const wanted = typeof req.data?.version === "string" ? req.data.version : undefined;
  const { version, versionLabel: label, versions, picked, scanFull } = await versionFights(uid, name, wanted, kindParam(req.data?.kind));
  const { rows, fetched, failed } = await fillIndicators(uid, picked, name, Number(leek.farmerId));
  return {
    // `scanFull` : limite de lecture atteinte, versions et combats tirés d'un échantillon peut-être tronqué.
    leekName: name, version, versionLabel: label, versions, catchUp, scanFull,
    fetched, failed, ...aggregate(rows, name),
  };
});

/**
 * Analyse un seul combat de l'appelant (page « Analyse du combat ») : indicateurs (`fight/get`) et rapport tour par tour
 * tiré du journal de l'IA (`fight/get-logs`, session du compte du combat). Indicateurs et résumé rangés dans le combat,
 * rapport complet dans `fightReports/{id}` ; un combat déjà analysé à la version courante les rend sans appel à Leek Wars,
 * sauf avec `force: true` (« Réanalyser », compté dans le plafond du jour). Journal illisible : l'analyse rangée
 * précédente est rendue avec `logsError`. Sans journal lisible, le rapport n'est pas rangé (nouvel essai au prochain
 * appel) et `logsError` dit pourquoi. Pas de Claude. Avec `test: true`, lit un combat de test (`testFights`, même contrôle
 * du propriétaire) ; son détail brut est rangé à part dans `fightRaw`, marqué `test: true`, pour l'export seulement.
 */
export const analyzeFight = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 120 }, async (req) => {
  const uid = await requireMember(req);
  const id = Number(req.data?.fightId);
  if (!Number.isInteger(id) || id <= 0) throw new HttpsError("invalid-argument", "Combat inconnu.");
  const test = req.data?.test === true;
  const ref = getFirestore().doc(`${test ? "testFights" : "fights"}/${id}`);
  const d = await ref.get();
  if (!d.exists || d.get("ownerUid") !== uid) throw new HttpsError("not-found", "Combat inconnu.");
  if (d.get("status") !== "done") throw new HttpsError("failed-precondition", "Combat pas encore terminé.");
  // Combat de test contre un de nos poireaux : le camp adverse a son propre journal, rangé au combat.
  if (test && req.data?.side === "opponent") {
    if (!d.get("opponent")) throw new HttpsError("not-found", "Ce combat n'a pas d'adversaire parmi tes poireaux.");
    return d.get("opponentReport")
      ? { indicators: d.get("opponentIndicators") ?? null, report: d.get("opponentReport") }
      : { indicators: d.get("opponentIndicators") ?? null, report: null, logsError: "Journal de l'adversaire illisible au moment du combat." };
  }
  const stored = storedIndicators(d);
  const storedReport = d.get("fightReport");
  // Rapport complet déjà rangé, de toute version : à part (`fightReports`), ou dans le document (combat de test, ou
  // combat analysé avant le rangement à part).
  const previous = storedReport && typeof storedReport === "object" && (test || !isReportSummary(storedReport))
    ? storedReport
    : storedReport ? await storedFullReport(id, uid) : null;
  // « Réanalyser » : pas de rapport rangé rendu tel quel ; propriétaire, délai d'une heure et plafond du jour tiennent.
  const force = req.data?.force === true;
  if (!force && stored && previous?.version === REPORT_VERSION) return { indicators: stored, report: previous };
  // Journal illisible il y a moins d'une heure : pas de nouvel appel à Leek Wars (connexions refusées en boucle).
  const failedAt = d.get("fightReportFailedAt")?.toMillis?.() ?? 0;
  if (stored && Date.now() - failedAt < LOGS_RETRY_MS) {
    return {
      indicators: stored, report: previous,
      logsError: d.get("fightReportError") ?? "Journal de l'IA illisible : réessaie dans une heure.",
    };
  }
  // Analyse forcée : un combat lu sur Leek Wars compte dans le plafond du jour de l'analyse en lot (`DAILY_FIGHTS`).
  const db = getFirestore();
  const usageRef = db.doc(`usage/reports-${uid}-${new Date().toISOString().slice(0, 10)}`);
  const gate = force
    ? new LeekWarsGate(await db.runTransaction(async (t) => {
      const used = Number((await t.get(usageRef)).get("fights") ?? 0);
      const r = reservation(used, DAILY_FIGHTS, 1);
      if (r > 0) t.set(usageRef, { fights: used + r, uid }, { merge: true });
      return r;
    }), Date.now() + BUDGET_MS)
    : null;
  try {
    const r = await analyzeDoc(uid, d, { test, beforeLeekWars: gate?.forFight().before });
    // Journal illisible : l'analyse rangée précédente reste affichée, avec la raison.
    return { indicators: r.indicators, report: r.report ?? previous, logsError: r.logsError };
  } catch (e: any) {
    if (e instanceof BatchStop) {
      throw new HttpsError("resource-exhausted", e.reason === "plafond"
        ? `Plafond de ${DAILY_FIGHTS} combats lus sur Leek Wars par jour atteint : réessaie demain.`
        : "Temps écoulé avant la lecture sur Leek Wars : réessaie.");
    }
    throw e;
  } finally {
    if (gate && gate.unused > 0) {
      await usageRef.update({ fights: FieldValue.increment(-gate.unused) }).catch((e: any) =>
        console.error(`Réanalyse du combat ${id} : plafond du jour non rendu`, e?.message ?? e));
    }
  }
});

/** Rapport complet d'un combat rangé dans `fightReports/{id}`, ou null s'il manque ou n'est pas à l'appelant. */
export async function storedFullReport(id: number, uid: string): Promise<any | null> {
  const r = await getFirestore().doc(`fightReports/${id}`).get();
  return r.exists && r.get("ownerUid") === uid ? (r.get("report") ?? null) : null;
}

/**
 * Analyse en lot des journaux des combats de l'appelant (« Décrypter avec Claude », avant l'appel à Claude) : même analyse
 * que `analyzeFight`, combat par combat dans l'ordre reçu, au débit de `lwGet`/`lwAuth`. Chaque combat est revérifié
 * (propriétaire, terminé, hors test) ; un combat déjà à jour, au journal plus disponible ou en échec récent est ignoré.
 * Une erreur sur un combat est journalisée et comptée, le lot continue. Plafond de `DAILY_FIGHTS` combats lus sur Leek Wars
 * par jour : réservés au départ, rendus à la fin s'ils n'ont pas servi. S'arrête au budget de temps ; `traites` est le
 * nombre de combats passés, depuis le début de la liste, `restants` ceux que l'app renverra. Pas de Claude.
 */
export const analyzeReports = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 300 }, async (req) => {
  const uid = await requireMember(req);
  return runReportBatch(uid, parseFightIds(req.data?.fightIds), Date.now() + BUDGET_MS);
});

/** Corps de `analyzeReports`, partagé avec l'analyse planifiée (`autoAnalyzeReports`) : ids déjà validés. */
export async function runReportBatch(uid: string, ids: number[], deadline: number) {
  const db = getFirestore();
  const usageRef = db.doc(`usage/reports-${uid}-${new Date().toISOString().slice(0, 10)}`);
  const reserved = await db.runTransaction(async (t) => {
    const used = Number((await t.get(usageRef)).get("fights") ?? 0);
    const r = reservation(used, DAILY_FIGHTS, ids.length);
    if (r > 0) t.set(usageRef, { fights: used + r, uid }, { merge: true });
    return r;
  });
  const out = { traites: 0, faits: 0, aJour: 0, indisponibles: 0, recents: 0, erreurs: 0, aRevoir: [] as number[] };
  const gate = new LeekWarsGate(reserved, deadline);
  let plafond = false;
  let texts: ReturnType<typeof reportTexts> | null = null;
  try {
    const docs = await db.getAll(...ids.map((id) => db.doc(`fights/${id}`)));
    for (const [k, d] of docs.entries()) {
      if (Date.now() >= deadline) break;
      const state = reportState(d.exists ? d.data() : null, uid, Date.now(), LOGS_RETRY_MS);
      if (state === "a-jour") out.aJour++;
      else if (state === "indisponible") out.indisponibles++;
      else if (state === "recent") {
        out.recents++;
        out.aRevoir.push(ids[k]);
      } else if (state === "refuse") {
        out.erreurs++;
        out.aRevoir.push(ids[k]);
        console.error(`Analyse en lot : combat ${ids[k]} refusé (absent, d'un autre utilisateur, pas terminé ou de test)`);
      } else {
        const guard = gate.forFight();
        try {
          const r = await analyzeDoc(uid, d, { beforeLeekWars: guard.before, texts: () => (texts ??= reportTexts()) });
          if (r.report) out.faits++;
          else if (r.logsGone) out.indisponibles++;
          else {
            out.erreurs++;
            out.aRevoir.push(ids[k]);
          }
        } catch (e: any) {
          if (e instanceof BatchStop) {
            // Combat interrompu avant une requête : rien n'est écrit, il n'est pas compté et reste à faire.
            guard.cancel();
            plafond = e.reason === "plafond";
            break;
          }
          out.erreurs++;
          out.aRevoir.push(ids[k]);
          console.error(`Analyse en lot : combat ${ids[k]} non analysé`, e?.message ?? e);
        }
      }
      out.traites = k + 1;
    }
  } finally {
    if (gate.unused > 0) {
      await usageRef.update({ fights: FieldValue.increment(-gate.unused) }).catch((e: any) =>
        console.error("Analyse en lot : plafond du jour non rendu", e?.message ?? e));
    }
  }
  return { ...out, restants: ids.length - out.traites, plafond, plafondJour: DAILY_FIGHTS };
}

/** Combats terminés les plus récents d'un éleveur examinés à chaque passage planifié. */
const AUTO_SCAN = 40;

/**
 * Analyse planifiée des journaux (toutes les 10 min) : pour chaque éleveur, ses `AUTO_SCAN` derniers combats terminés dont le
 * journal reste à analyser passent par `runReportBatch` (même plafond du jour, mêmes règles). Gratuit (Leek Wars seulement,
 * pas de Claude) : « Décrypter avec Claude » n'a plus qu'à appeler Claude. 4 min au plus pour tous les éleveurs.
 */
export const autoAnalyzeReports = onSchedule(
  { schedule: "every 10 minutes", secrets: [ACCOUNTS_KEY], timeoutSeconds: 300, retryCount: 0 },
  async () => {
    const db = getFirestore();
    const until = Date.now() + 240_000;
    // Comptes dont Leek Wars accepte le mot de passe, par éleveur : un compte refusé n'est jamais reconnecté ici.
    const accounts = await db.collection("accounts").select("ownerUid", "farmerId", "credentialsRefused", "credentialsRefusedAt").get();
    const healthy = new Map<string, Set<number>>();
    for (const d of accounts.docs) {
      const uid = d.get("ownerUid");
      if (typeof uid !== "string" || !uid || credentialsMarked(d.data())) continue;
      if (!healthy.has(uid)) healthy.set(uid, new Set());
      healthy.get(uid)!.add(Number(d.get("farmerId") ?? d.id));
    }
    for (const [uid, farmers] of healthy) {
      if (Date.now() > until) break;
      try {
        const snap = await db.collection("fights").where("ownerUid", "==", uid).where("status", "==", "done")
          .orderBy("date", "desc").limit(AUTO_SCAN).get();
        const now = Date.now();
        // Combat fini depuis moins de 10 min : journal peut-être pas encore prêt, il attend le passage suivant.
        const ids = snap.docs.filter((d) => farmers.has(Number(d.get("farmerId"))) && Number(d.get("date") ?? 0) <= now / 1000 - LOGS_NOT_READY_S &&
          reportState(d.data(), uid, now, LOGS_RETRY_MS) === "a-faire").map((d) => Number(d.id));
        if (!ids.length) continue;
        const r = await runReportBatch(uid, ids, until);
        console.log(`Analyse planifiée de ${uid} : ${r.faits} analysés, ${r.erreurs} en erreur, ${r.restants} restants`);
      } catch (e: any) {
        console.error(`Analyse planifiée de ${uid} impossible`, e?.message ?? e);
      }
    }
  },
);

export type AnalyzeOptions = {
  /** Combat de test (`testFights`) : rien n'est rangé dans `fightRaw`. */
  test?: boolean;
  /** Appelée avant chaque requête à Leek Wars : lève `BatchStop` pour arrêter le combat sans rien écrire. */
  beforeLeekWars?: () => void;
  /** Lecture du rangement (`loadRaw` par défaut ; remplacée par les tests). */
  load?: typeof loadRaw;
  /** Textes du rapport, lus une fois par appel en lot. Par défaut `reportTexts()`. */
  texts?: () => Promise<[Record<string, string>, Record<string, string>]>;
};

/**
 * Indicateurs et rapport d'un combat de l'appelant (propriétaire vérifié par l'appelant). Les indicateurs et le résumé du
 * rapport (`reportSummary`) sont rangés dans le combat, le rapport complet dans `fightReports/{id}`, dans la même écriture ;
 * un combat de test garde son rapport complet dans `testFights/{id}`. Lu par
 * `analyzeFight` (un combat) et `analyzeReports` (en lot). `logsGone` : Leek Wars ne rend plus le journal (combat purgé) ;
 * le combat est marqué `fightReportUnavailable` pour que l'analyse en lot ne le retente pas.
 */
export async function analyzeDoc(uid: string, d: FirebaseFirestore.DocumentSnapshot, opts: AnalyzeOptions = {}) {
  const id = Number(d.id);
  const test = opts.test === true;
  const ref = d.ref;
  const stored = storedIndicators(d);
  // Combat déjà rangé (archive ou app) : pas d'appel à Leek Wars pour le détail, ni pour le journal s'il y est.
  const raw = test ? null : await (opts.load ?? loadRaw)(id).catch((e) => {
    console.error(`Combat ${id} : rangement illisible`, e?.message ?? e);
    return null;
  });
  let f: any = raw?.fight;
  if (!f) opts.beforeLeekWars?.();
  try {
    // Sans session, Leek Wars refuse certains combats (409 fight_with_secret_trophy) : nouvel essai avec celle du compte.
    f ??= await lwGet<any>(`fight/get/${id}`).catch(async (e: any) => {
      console.warn(`Combat ${id} : détail public refusé, essai avec la session du compte`, e?.message ?? e);
      const fid = Number(d.get("farmerId"));
      await ownedDoc(`accounts/${fid}`, uid, "Compte du combat inconnu.");
      opts.beforeLeekWars?.();
      return lwAuth<any>(fid, "GET", `fight/get/${id}`, undefined, { relogin: false });
    });
  } catch (e: any) {
    // Lot arrêté avant la seconde requête : rien n'est écrit.
    if (e instanceof BatchStop) throw e;
    console.error(`Combat ${id} : détail illisible`, e?.message ?? e);
    await ref.update({ indicatorsFailedAt: FieldValue.serverTimestamp() });
    throw new HttpsError("unavailable", "Leek Wars ne rend pas le détail de ce combat.");
  }
  const names: string[] = d.get("usNames") ?? [];
  const ind = stored ?? safeIndicators(f, names, await loadCostOf());
  if (!ind) {
    await ref.update({ indicatorsFailedAt: FieldValue.serverTimestamp() });
    throw new HttpsError("internal", "Détail du combat illisible : indicateurs incalculables.");
  }
  let logs: RawFightLogs | null = null;
  let logsError: string | null = null;
  let logsGone = false;
  const fid = Number(d.get("farmerId"));
  // Garde vérifiée avant toute écriture : un combat arrêté ici (budget, plafond) ne laisse rien.
  const storedLogs = raw?.logs?.[String(fid)] as RawFightLogs | undefined;
  if (!storedLogs) opts.beforeLeekWars?.();
  try {
    if (!raw && !test) await saveFightRaw(f, "app");
  } catch (e: any) {
    console.error(`Combat ${id} : rangement du détail impossible`, e?.message ?? e);
  }
  try {
    // Session et journal du compte du combat seulement, revérifié : il doit appartenir à l'appelant.
    await ownedDoc(`accounts/${fid}`, uid, "Compte du combat inconnu.");
    logs = storedLogs ?? await lwAuth<RawFightLogs>(fid, "GET", `fight/get-logs/${id}`);
    if (!storedLogs && !test) {
      await saveLogsRaw(id, fid, logs, "app").catch((e) => console.error(`Combat ${id} : journal non rangé`, e?.message ?? e));
    }
  } catch (e: any) {
    console.error(`Combat ${id} : journal de l'IA illisible`, e?.message ?? e);
    logsGone = logsGoneFor(e instanceof LwError ? e.status : null, Date.now() / 1000 - Number(f?.date ?? 0));
    logsError = logsGone
      ? "Journal de l'IA plus disponible sur Leek Wars (combat trop ancien)."
      : "Journal de l'IA illisible : session du compte refusée, ou combat trop ancien.";
  }
  const [texts, entityNames] = logs ? await (opts.texts ?? reportTexts)() : [{}, {}];
  const report = fightReport(f, logs, names, texts, entityNames);
  // Rapport complet à ranger à part : le nouveau, ou l'ancien encore rangé en entier dans le combat (déplacé sans perte).
  const old = d.get("fightReport");
  const full = test ? null : logs ? report : old && typeof old === "object" && !isReportSummary(old) ? old : null;
  try {
    const batch = getFirestore().batch();
    batch.update(ref, {
      indicators: ind, indicatorsFailedAt: FieldValue.delete(),
      ...(logs
        ? {
          fightReport: test ? report : reportSummary(report), fightReportFailedAt: FieldValue.delete(),
          fightReportError: FieldValue.delete(), fightReportUnavailable: FieldValue.delete(),
        }
        : {
          fightReportFailedAt: FieldValue.serverTimestamp(), fightReportError: logsError,
          ...(logsGone ? { fightReportUnavailable: FieldValue.serverTimestamp() } : {}),
          ...(full ? { fightReport: reportSummary(full) } : {}),
        }),
    });
    if (full) {
      batch.set(getFirestore().doc(`fightReports/${id}`), {
        ownerUid: uid, fightId: id, farmerId: fid, report: full, updatedAt: FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  } catch (e) {
    console.error(`Combat ${id} : rapport non rangé`, e);
  }
  return { indicators: ind, report: logs ? report : null, logsError, logsGone };
}
