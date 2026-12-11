import { selectFights, tally, versionKey, withFarmerTalents } from "./fightSet";
import { aggregate, FightIndicators } from "./indicators";
import { fillIndicators } from "./analysis";
import { usageByItem } from "./gameRules";

/**
 * Échantillon des recommandations : les 50 derniers combats joués avec l'équipement actuel du poireau, toutes versions d'IA
 * confondues (`selectFights`, combats de test exclus), et profil des adversaires rencontrés. L'équipement porté est rangé dans
 * chaque combat (`summarizeFight` : `us[].equipment`, ids d'objets) ; un combat sans équipement rangé n'est pas retenu et est
 * compté. Fonctions pures (`sameEquipment`, `opponentProfile`, `median`) testées par `test/leekSample.test.js`.
 */

export const SAMPLE_SIZE = 50;
const SCAN = 500;

type Worn = { weapons?: { template: number }[]; chips?: { template: number }[] };
type Equipment = { weapons?: unknown[]; chips?: unknown[] } | null | undefined;

const sorted = (l: unknown[]) => l.map(Number).sort((a, b) => a - b).join(",");

/** Même équipement (armes et puces, ensembles d'ids d'objets) que celui porté par le poireau ; null : équipement non rangé. */
export function sameEquipment(eq: Equipment, leek: Worn): boolean | null {
  if (!eq || !Array.isArray(eq.weapons) || !Array.isArray(eq.chips)) return null;
  return sorted(eq.weapons) === sorted((leek.weapons ?? []).map((w) => w.template)) &&
    sorted(eq.chips) === sorted((leek.chips ?? []).map((c) => c.template));
}

/** Médiane d'une série (valeurs non numériques écartées), avec son échantillon. */
export function median(values: unknown[]): { n: number; mediane: number | null } {
  const v = values.filter((x): x is number => typeof x === "number" && Number.isFinite(x)).sort((a, b) => a - b);
  if (!v.length) return { n: 0, mediane: null };
  const m = Math.floor(v.length / 2);
  return { n: v.length, mediane: Math.round((v.length % 2 ? v[m] : (v[m - 1] + v[m]) / 2) * 10) / 10 };
}

type SampleFight = { them?: any[]; indicators?: FightIndicators | null };

/**
 * Adversaires rencontrés : médianes des PV au début du combat, du niveau et du talent de chaque poireau adverse (invocations
 * exclues) ; boucliers absolu et relatif de la cible au moment de nos coups, médiane des moyennes par combat (combats analysés
 * depuis l'ajout de cette mesure, ou complétés depuis leur détail rangé par `fillIndicators` ; sans détail rangé, inconnus :
 * `n` le dit).
 */
export function opponentProfile(fights: SampleFight[], name: string) {
  const them = fights.flatMap((f) => (Array.isArray(f.them) ? f.them : []));
  const ours = fights.map((f) => f.indicators?.leeks?.find((l) => l.name === name)).filter((l) => l && (l.hitsOut ?? 0) > 0);
  return {
    pv: median(them.map((l) => l?.stats?.life)),
    niveau: median(them.map((l) => l?.level)),
    talent: median(them.map((l) => l?.talent)),
    bouclierAbsolu: median(ours.map((l) => l!.enemyAbsShield)),
    bouclierRelatif: median(ours.map((l) => l!.enemyRelShield)),
    coupsRecusParTour: median(fights.map((f) => {
      const l = f.indicators?.leeks?.find((x) => x.name === name);
      return l && l.hitsIn != null && l.turns ? l.hitsIn / l.turns : null;
    })),
  };
}

/**
 * Combats d'un poireau joués avec son équipement actuel (50 au plus, les plus récents), indicateurs manquants calculés
 * (`fillIndicators`), décompte (`tally`), agrégat, usages des objets et profil des adversaires.
 */
export async function equipmentSample(uid: string, leek: any) {
  const name = String(leek.name);
  const { fights, scanFull, scanned } = await selectFights(uid, { leekName: name, scan: SCAN });
  let unknown = 0;
  let other = 0;
  const picked = fights.filter((d) => {
    const same = sameEquipment((d.get("us") ?? []).find((l: any) => l?.name === name)?.equipment, leek);
    if (same == null) unknown++;
    else if (!same) other++;
    return same === true;
  }).slice(0, SAMPLE_SIZE);
  const { rows } = await fillIndicators(uid, picked, name, Number(leek.farmerId));
  const data = (await withFarmerTalents(picked)).map((f, i) => ({ ...f, indicators: rows[i].indicators }));
  const versions: Record<string, number> = {};
  for (const f of data) versions[versionKey(f.aiVersion)] = (versions[versionKey(f.aiVersion)] ?? 0) + 1;
  const t = tally(data);
  const r1 = (v: number) => Math.round(v * 10) / 10;
  return {
    combats: picked.length, lus: scanned, lectureTronquee: scanFull, equipementInconnu: unknown, autreEquipement: other,
    versions,
    bilan: { total: t.n, victoires: t.wins, nuls: t.draws, defaites: t.losses, inconnus: t.unknown,
      avecTalents: t.rated, scoreObserve: r1(t.score), scoreAttendu: r1(t.expected), ecart: r1(t.score - t.expected) },
    agregat: aggregate(rows, name),
    usages: usageByItem(rows.map((r) => ({ result: r.result, uses: r.indicators?.leeks?.find((l) => l.name === name)?.uses ?? null }))),
    adversaires: opponentProfile(data, name),
    toursJoues: median(rows.map((r) => r.indicators?.leeks?.find((l) => l.name === name)?.turns)),
  };
}
