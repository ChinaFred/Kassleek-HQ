import { onCall, HttpsError } from "firebase-functions/v2/https";
import { FieldValue, getFirestore } from "firebase-admin/firestore";
import { lwGet } from "./leekwars";
import { requireMember, ownedDoc } from "./access";
import { frenchTexts, syncCatalog } from "./sync";
import { ACCOUNTS_KEY } from "./crypto";
import { lwAuth } from "./session";
import { fightReport, RawFightLogs, REPORT_VERSION } from "./fightReport";
import { loadRaw, saveFightRaw, saveLogsRaw } from "./rawStore";
import { usageByItem } from "./gameRules";
import { catchUpAccount } from "./archive";
import { aggregate, costOfCatalog, CostOf, FightIndicators, indicatorsOf, INDICATORS_VERSION } from "./indicators";

/** Plafond de combats analysés par appel (et donc de `fight/get` de rattrapage). */
const MAX_FIGHTS = 50;
/** Combats lus pour trouver ceux de la version demandée. */
const SCAN = 500;

/** Délai avant de retenter un combat dont le détail n'a pas pu être lu ou analysé. */
const RETRY_MS = 7 * 24 * 3600 * 1000;

/** Délai avant de relire le journal de l'IA d'un combat après un échec (session refusée, combat purgé). */
const LOGS_RETRY_MS = 3600 * 1000;

/** Clé de version d'IA d'un combat : commit publié, ou « inconnue » (combat lancé depuis l'app, sans publication connue). */
const versionKey = (v: any): string => (typeof v?.commit === "string" ? v.commit : "inconnue");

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
 * Combats d'un poireau pour une version d'IA, combats de test exclus : les 50 plus récents de `wanted`, par défaut de
 * la dernière version connue (les combats lancés depuis l'app n'ont pas de version publiée). Rend aussi les versions
 * jouées, de la plus récente à la plus ancienne. Lu par `analyzeFights` et par les recommandations (J9).
 */
export async function versionFights(uid: string, name: string, wanted?: string) {
  const snap = await getFirestore().collection("fights").where("ownerUid", "==", uid).where("usNames", "array-contains", name)
    .orderBy("date", "desc").limit(SCAN).get();
  const done = snap.docs.filter((d) => d.get("status") === "done" && d.get("context") !== 0);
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
  return { version, versionLabel: versionLabel(picked[0].get("aiVersion")), versions: [...versions.values()], picked };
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

/**
 * Analyse les 50 derniers combats d'un poireau pour une version d'IA (par défaut la dernière jouée), combats de test
 * exclus. Rattrape les indicateurs manquants par `fight/get` (séquentiel, espacé par `lwGet`), les écrit, puis rend
 * l'agrégat par résultat. Pas de Claude.
 */
export const analyzeFights = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 300 }, async (req) => {
  const uid = await requireMember(req);
  const leek = await ownedDoc(`leeks/${Number(req.data?.leekId)}`, uid, "Poireau inconnu : lance une synchro.");
  const name = String(leek.name);
  // Combats récents du compte rangés d'abord : l'analyse porte sur les données les plus récentes.
  const catchUp = await catchUpAccount(uid, Number(leek.farmerId));
  const wanted = typeof req.data?.version === "string" ? req.data.version : undefined;
  const { version, versionLabel: label, versions, picked } = await versionFights(uid, name, wanted);

  let costOf: CostOf | null = null;
  let fetched = 0;
  let failed = 0;
  const rows: { result: string | null; indicators: FightIndicators | null }[] = [];
  for (const d of picked) {
    let ind = storedIndicators(d);
    // Échec récent noté : pas de nouvel appel à leekwars.com avant RETRY_MS (évite de relire en boucle un combat purgé).
    const failedAt: number = d.get("indicatorsFailedAt")?.toMillis?.() ?? 0;
    if (!ind && Date.now() - failedAt < RETRY_MS) {
      failed++;
    } else if (!ind) {
      try {
        costOf ??= await loadCostOf();
        // Détail rangé d'abord ; sinon lu avec la session du compte (certains combats l'exigent), puis rangé.
        let f = (await loadRaw(Number(d.id)))?.fight;
        if (!f) {
          // Session du compte du combat seulement, revérifié : il doit appartenir à l'appelant.
          const fid = Number(d.get("farmerId") ?? leek.farmerId);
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
    rows.push({ result: d.get("result") ?? null, indicators: ind });
  }
  return {
    leekName: name, version, versionLabel: label, versions, catchUp,
    fetched, failed, ...aggregate(rows, name),
  };
});

/**
 * Agrégat des indicateurs déjà rangés sur les 50 derniers combats de la dernière version connue, sans aucune lecture
 * sur leekwars.com : les combats sans indicateurs à jour sont comptés dans `noDetail` (l'éleveur lance l'analyse
 * depuis la fiche pour les rattraper). Lu par les recommandations (J9).
 */
export async function storedAggregate(uid: string, name: string) {
  const { version, versionLabel: label, picked } = await versionFights(uid, name);
  const rows = picked.map((d) => ({ result: (d.get("result") as string | undefined) ?? null, indicators: storedIndicators(d) }));
  // Usage réel de chaque objet du poireau (recommandations : garde du remplacement, méthode de Claude).
  const usages = usageByItem(rows.map((r) => ({ result: r.result, uses: r.indicators?.leeks?.find((l) => l.name === name)?.uses ?? null })));
  return { version, versionLabel: label, ...aggregate(rows, name), usages };
}

/**
 * Analyse un seul combat de l'appelant (page « Analyse du combat ») : indicateurs (`fight/get`) et rapport tour par tour
 * tiré du journal de l'IA (`fight/get-logs`, session du compte du combat). Les deux sont rangés dans le combat ; un
 * combat déjà analysé les rend sans appel. Sans journal lisible, le rapport n'est pas rangé (nouvel essai au prochain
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
  if (stored && storedReport?.version === REPORT_VERSION) return { indicators: stored, report: storedReport };
  // Journal illisible il y a moins d'une heure : pas de nouvel appel à Leek Wars (connexions refusées en boucle).
  const failedAt = d.get("fightReportFailedAt")?.toMillis?.() ?? 0;
  if (stored && Date.now() - failedAt < LOGS_RETRY_MS) {
    return { indicators: stored, report: null, logsError: d.get("fightReportError") ?? "Journal de l'IA illisible : réessaie dans une heure." };
  }
  // Combat déjà rangé (archive ou app) : pas d'appel à Leek Wars pour le détail, ni pour le journal s'il y est.
  const raw = test ? null : await loadRaw(id).catch((e) => {
    console.error(`Combat ${id} : rangement illisible`, e?.message ?? e);
    return null;
  });
  let f: any = raw?.fight;
  try {
    // Sans session, Leek Wars refuse certains combats (409 fight_with_secret_trophy) : nouvel essai avec celle du compte.
    f ??= await lwGet<any>(`fight/get/${id}`).catch(async (e: any) => {
      console.warn(`Combat ${id} : détail public refusé, essai avec la session du compte`, e?.message ?? e);
      const fid = Number(d.get("farmerId"));
      await ownedDoc(`accounts/${fid}`, uid, "Compte du combat inconnu.");
      return lwAuth<any>(fid, "GET", `fight/get/${id}`, undefined, { relogin: false });
    });
  } catch (e: any) {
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
  const fid = Number(d.get("farmerId"));
  try {
    if (!raw && !test) await saveFightRaw(f, "app");
  } catch (e: any) {
    console.error(`Combat ${id} : rangement du détail impossible`, e?.message ?? e);
  }
  try {
    // Session et journal du compte du combat seulement, revérifié : il doit appartenir à l'appelant.
    await ownedDoc(`accounts/${fid}`, uid, "Compte du combat inconnu.");
    const stored = raw?.logs?.[String(fid)];
    logs = (stored as RawFightLogs | undefined) ?? await lwAuth<RawFightLogs>(fid, "GET", `fight/get-logs/${id}`);
    if (!stored && !test) {
      await saveLogsRaw(id, fid, logs, "app").catch((e) => console.error(`Combat ${id} : journal non rangé`, e?.message ?? e));
    }
  } catch (e: any) {
    console.error(`Combat ${id} : journal de l'IA illisible`, e?.message ?? e);
    logsError = "Journal de l'IA illisible : session du compte refusée, ou combat trop ancien.";
  }
  const [texts, entityNames] = logs ? await reportTexts() : [{}, {}];
  const report = fightReport(f, logs, names, texts, entityNames);
  try {
    await ref.update({
      indicators: ind, indicatorsFailedAt: FieldValue.delete(),
      ...(logs
        ? { fightReport: report, fightReportFailedAt: FieldValue.delete(), fightReportError: FieldValue.delete() }
        : { fightReportFailedAt: FieldValue.serverTimestamp(), fightReportError: logsError }),
    });
  } catch (e) {
    console.error(`Combat ${id} : rapport non rangé`, e);
  }
  return { indicators: ind, report: logs ? report : null, logsError };
});
