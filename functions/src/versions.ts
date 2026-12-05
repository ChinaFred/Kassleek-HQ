import { onCall } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";
import { requireMember } from "./access";
import { ACCOUNTS_KEY } from "./crypto";
import { catchUpAccount } from "./archive";

/**
 * Évolution des versions de l'IA d'un poireau depuis la reprise (page « Évolution des versions ») : pour chaque version,
 * victoires obtenues face aux victoires attendues d'après le talent des deux camps avant le combat, en solo et en équipe,
 * avec la marge due au hasard ; comparaison avec la version précédente ; talent du poireau combat après combat.
 * Combats de test, battle royales et combats entre nos propres poireaux exclus. Fonction pure `versionsOf` testée par
 * `test/versions.test.js`.
 */

/** Reprise du développement de l'IA (27 novembre 2026, 0 h UTC), choisie par l'éleveur : début de l'historique comparé. */
export const REPRISE = Date.UTC(2026, 10, 27) / 1000;
const BATTLE_ROYALE = 3;
const MAX_FIGHTS = 2000;
const MAX_POINTS = 400;

type Side = { name?: string; talent?: number | null }[];
export type VersionFight = {
  date: number; type: number; context: number; result: string | null; us?: Side; them?: Side;
  aiVersion?: { commit?: string; number?: number | null; subject?: string; version?: string } | null;
};

/** Bilan d'une série de combats : victoires (nul = ½), attendues, écart, marge à 95 % (1,96 écart-type). */
export type Tally = { n: number; wins: number; draws: number; losses: number; observed: number; expected: number; gap: number; margin: number };

const mean = (s: Side | undefined) => {
  const t = (s ?? []).map((l) => l.talent).filter((x): x is number => typeof x === "number");
  return t.length ? t.reduce((a, b) => a + b, 0) / t.length : null;
};
const r1 = (v: number) => Math.round(v * 10) / 10;

function tally(fights: VersionFight[]): Tally & { variance: number } {
  let n = 0, wins = 0, draws = 0, losses = 0, observed = 0, expected = 0, variance = 0;
  for (const f of fights) {
    const a = mean(f.us), b = mean(f.them);
    if (a == null || b == null || !["win", "draw", "loss"].includes(f.result ?? "")) continue;
    const e = 1 / (1 + 10 ** ((b - a) / 400));
    n++;
    expected += e;
    variance += e * (1 - e);
    if (f.result === "win") wins++;
    else if (f.result === "draw") draws++;
    else losses++;
    observed += f.result === "win" ? 1 : f.result === "draw" ? 0.5 : 0;
  }
  return {
    n, wins, draws, losses, observed: r1(observed), expected: r1(expected), gap: r1(observed - expected),
    margin: r1(1.96 * Math.sqrt(variance)), variance,
  };
}

const kindOf = (f: VersionFight) => (f.type === 0 ? "solo" : "equipe");

/**
 * Versions jouées par le poireau `name`, de la plus ancienne à la plus récente, et points de talent. `ourNames` : tous nos
 * poireaux (un combat contre l'un d'eux est exclu).
 */
export function versionsOf(fights: VersionFight[], name: string, ourNames: string[]) {
  const ours = new Set(ourNames);
  const kept = fights
    .filter((f) => f.context !== 0 && f.type !== BATTLE_ROYALE && !(f.them ?? []).some((l) => ours.has(String(l.name))))
    .sort((a, b) => a.date - b.date);
  const groups = new Map<string, { key: string; number: number | null; title: string; from: number; to: number; fights: VersionFight[] }>();
  for (const f of kept) {
    const key = typeof f.aiVersion?.commit === "string" ? f.aiVersion.commit : "inconnue";
    const g = groups.get(key) ?? {
      key, number: Number.isInteger(f.aiVersion?.number) ? (f.aiVersion!.number as number) : null,
      title: String(f.aiVersion?.version ?? f.aiVersion?.subject ?? ""), from: f.date, to: f.date, fights: [],
    };
    g.to = f.date;
    g.fights.push(f);
    groups.set(key, g);
  }
  const versions = [...groups.values()].sort((a, b) => a.from - b.from).map((g) => {
    const all = tally(g.fights);
    const solo = tally(g.fights.filter((f) => kindOf(f) === "solo"));
    const equipe = tally(g.fights.filter((f) => kindOf(f) === "equipe"));
    const strip = ({ variance, ...t }: Tally & { variance: number }) => t;
    return { key: g.key, number: g.number, title: g.title.slice(0, 300), from: g.from, to: g.to,
      all: strip(all), solo: strip(solo), equipe: strip(equipe), variance: all.variance };
  });
  // Comparaison avec la version précédente : écart par combat (victoires de plus que prévu, pour 10 combats) et sa marge.
  const out = versions.map((v, i) => {
    const prev = i > 0 ? versions[i - 1] : null;
    const rate = (x: typeof v) => (x.all.n ? (x.all.observed - x.all.expected) / x.all.n : 0);
    const se = (x: typeof v) => (x.all.n ? Math.sqrt(x.variance) / x.all.n : 0);
    const vsPrevious = prev && v.all.n && prev.all.n
      ? { per10: r1(10 * (rate(v) - rate(prev))), margin10: r1(10 * 1.96 * Math.sqrt(se(v) ** 2 + se(prev) ** 2)) }
      : null;
    const { variance, ...rest } = v;
    return { ...rest, vsPrevious };
  });
  const talent = kept
    .map((f) => ({ date: f.date, talent: (f.us ?? []).find((l) => l.name === name)?.talent }))
    .filter((p): p is { date: number; talent: number } => typeof p.talent === "number");
  const step = Math.max(1, Math.ceil(talent.length / MAX_POINTS));
  return {
    since: REPRISE, excluded: fights.length - kept.length, versions: out,
    talent: talent.filter((_, i) => i % step === 0 || i === talent.length - 1),
  };
}

/** Évolution des versions d'un poireau de l'appelant depuis la reprise, après rangement de ses combats récents. Pas de Claude. */
export const versionHistory = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 120 }, async (req) => {
  const uid = await requireMember(req);
  const db = getFirestore();
  const leeks = (await db.collection("leeks").where("ownerUid", "==", uid).get()).docs.map((d) => d.data());
  const leek = leeks.find((l) => l.id === Number(req.data?.leekId));
  if (!leek) return { leeks: leeks.map((l) => ({ id: l.id, name: l.name })), history: null };
  // Combats récents du compte rangés d'abord : l'historique va jusqu'au dernier combat.
  const catchUp = await catchUpAccount(uid, Number(leek.farmerId));
  const snap = await db.collection("fights").where("ownerUid", "==", uid).where("usNames", "array-contains", leek.name)
    .where("date", ">=", REPRISE).orderBy("date", "desc").limit(MAX_FIGHTS).get();
  const fights = snap.docs.filter((d) => d.get("status") === "done").map((d) => d.data() as VersionFight);
  return {
    leeks: leeks.map((l) => ({ id: l.id, name: l.name })),
    history: versionsOf(fights, String(leek.name), leeks.map((l) => String(l.name))), catchUp,
  };
});
