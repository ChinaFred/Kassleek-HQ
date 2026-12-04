import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";
import { lwGet } from "./leekwars";
import { requireMember, ownedDoc } from "./access";
import { syncCatalog } from "./sync";
import { aggregate, costOfCatalog, CostOf, FightIndicators, indicatorsOf, INDICATORS_VERSION } from "./indicators";

/** Plafond de combats analysés par appel (et donc de `fight/get` de rattrapage). */
const MAX_FIGHTS = 50;
/** Combats lus pour trouver ceux de la version demandée. */
const SCAN = 500;

/** Clé de version d'IA d'un combat : commit publié, ou « inconnue » (combat lancé depuis l'app, sans publication connue). */
const versionKey = (v: any): string => (typeof v?.commit === "string" ? v.commit : "inconnue");

const versionLabel = (v: any): string => (typeof v?.commit === "string" ? `${v.commit} · ${v.version ?? v.subject ?? ""}` : "version inconnue");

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
 * Analyse les 50 derniers combats d'un poireau pour une version d'IA (par défaut la dernière jouée), combats de test
 * exclus. Rattrape les indicateurs manquants par `fight/get` (séquentiel, espacé par `lwGet`), les écrit, puis rend
 * l'agrégat par résultat. Pas de Claude.
 */
export const analyzeFights = onCall({ timeoutSeconds: 300 }, async (req) => {
  const uid = await requireMember(req);
  const leek = await ownedDoc(`leeks/${Number(req.data?.leekId)}`, uid, "Poireau inconnu : lance une synchro.");
  const name = String(leek.name);
  const db = getFirestore();
  const snap = await db.collection("fights").where("ownerUid", "==", uid).where("usNames", "array-contains", name)
    .orderBy("date", "desc").limit(SCAN).get();
  const done = snap.docs.filter((d) => d.get("status") === "done" && d.get("context") !== 0);
  if (!done.length) throw new HttpsError("failed-precondition", "Aucun combat terminé pour ce poireau.");
  // Versions jouées, de la plus récente à la plus ancienne : le client les propose au choix.
  const versions = new Map<string, { key: string; label: string; count: number }>();
  for (const d of done) {
    const v = d.get("aiVersion");
    const key = versionKey(v);
    const e = versions.get(key) ?? { key, label: versionLabel(v), count: 0 };
    e.count++;
    versions.set(key, e);
  }
  const version = typeof req.data?.version === "string" && req.data.version ? req.data.version : versionKey(done[0].get("aiVersion"));
  const picked = done.filter((d) => versionKey(d.get("aiVersion")) === version).slice(0, MAX_FIGHTS);
  if (!picked.length) throw new HttpsError("not-found", "Aucun combat de cette version pour ce poireau.");

  let costOf: CostOf | null = null;
  let fetched = 0;
  let failed = 0;
  const rows: { result: string | null; indicators: FightIndicators | null }[] = [];
  for (const d of picked) {
    let ind: FightIndicators | null = d.get("indicators") ?? null;
    if (ind?.version !== INDICATORS_VERSION) {
      ind = null;
      try {
        costOf ??= await loadCostOf();
        const f = await lwGet<any>(`fight/get/${d.id}`);
        ind = safeIndicators(f, d.get("usNames") ?? [name], costOf);
        if (ind) {
          await d.ref.update({ indicators: ind });
          fetched++;
        } else failed++;
      } catch (e: any) {
        failed++;
        console.error(`Combat ${d.id} : détail illisible`, e?.message ?? e);
      }
    }
    rows.push({ result: d.get("result") ?? null, indicators: ind });
  }
  return {
    leekName: name, version, versionLabel: versionLabel(picked[0].get("aiVersion")), versions: [...versions.values()],
    fetched, failed, ...aggregate(rows, name),
  };
});
