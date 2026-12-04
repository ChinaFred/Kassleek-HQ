import { onCall, HttpsError } from "firebase-functions/v2/https";
import { FieldValue, getFirestore } from "firebase-admin/firestore";
import { lwGet } from "./leekwars";
import { requireMember, ownedDoc } from "./access";
import { syncCatalog } from "./sync";
import { usageByItem } from "./gameRules";
import { aggregate, costOfCatalog, CostOf, FightIndicators, indicatorsOf, INDICATORS_VERSION } from "./indicators";

/** Plafond de combats analysés par appel (et donc de `fight/get` de rattrapage). */
const MAX_FIGHTS = 50;
/** Combats lus pour trouver ceux de la version demandée. */
const SCAN = 500;

/** Délai avant de retenter un combat dont le détail n'a pas pu être lu ou analysé. */
const RETRY_MS = 7 * 24 * 3600 * 1000;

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
export const analyzeFights = onCall({ timeoutSeconds: 300 }, async (req) => {
  const uid = await requireMember(req);
  const leek = await ownedDoc(`leeks/${Number(req.data?.leekId)}`, uid, "Poireau inconnu : lance une synchro.");
  const name = String(leek.name);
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
        const f = await lwGet<any>(`fight/get/${d.id}`);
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
    leekName: name, version, versionLabel: label, versions,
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
 * Analyse un seul combat de l'appelant (bouton « Analyser ce combat » du détail d'un combat) : lit `fight/get`,
 * calcule et range ses indicateurs, puis les rend. Un combat déjà analysé rend ses indicateurs sans appel. Pas de Claude.
 */
export const analyzeFight = onCall(async (req) => {
  const uid = await requireMember(req);
  const id = Number(req.data?.fightId);
  if (!Number.isInteger(id) || id <= 0) throw new HttpsError("invalid-argument", "Combat inconnu.");
  const ref = getFirestore().doc(`fights/${id}`);
  const d = await ref.get();
  if (!d.exists || d.get("ownerUid") !== uid) throw new HttpsError("not-found", "Combat inconnu.");
  if (d.get("status") !== "done") throw new HttpsError("failed-precondition", "Combat pas encore terminé.");
  const stored = storedIndicators(d);
  if (stored) return { indicators: stored };
  let f: any;
  try {
    f = await lwGet<any>(`fight/get/${id}`);
  } catch (e: any) {
    console.error(`Combat ${id} : détail illisible`, e?.message ?? e);
    await ref.update({ indicatorsFailedAt: FieldValue.serverTimestamp() });
    throw new HttpsError("unavailable", "Leek Wars ne rend pas le détail de ce combat.");
  }
  const ind = safeIndicators(f, d.get("usNames") ?? [], await loadCostOf());
  if (!ind) {
    await ref.update({ indicatorsFailedAt: FieldValue.serverTimestamp() });
    throw new HttpsError("internal", "Détail du combat illisible : indicateurs incalculables.");
  }
  await ref.update({ indicators: ind, indicatorsFailedAt: FieldValue.delete() });
  return { indicators: ind };
});
