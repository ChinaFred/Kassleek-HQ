import { onCall } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";
import { requireMember } from "./access";
import { ACCOUNTS_KEY } from "./crypto";
import { catchUpAccount } from "./archive";
import { FightFilter, kindOf, selectFights, tally, versionKey, withFarmerTalents } from "./fightSet";

/**
 * Évolution des versions de l'IA d'un poireau depuis la reprise (page « Évolution des versions ») : pour chaque version,
 * victoires obtenues face aux victoires attendues d'après le talent des deux camps avant le combat (`fightSet.tally`), tous
 * types, en solo, en fermier et en équipe, avec la marge due au hasard ; comparaison avec la version précédente ; talent du
 * poireau combat après combat. Combats de test, battle royales et combats entre nos propres poireaux exclus
 * (`versionFilter`). Fonction pure `versionsOf` testée par `test/versions.test.js`.
 */

/** Reprise du développement de l'IA (27 novembre 2026, 0 h UTC), choisie par l'éleveur : début de l'historique comparé. */
export const REPRISE = Date.UTC(2026, 10, 27) / 1000;
const MAX_FIGHTS = 2000;
const MAX_POINTS = 400;

type Side = { name?: string; talent?: number | null }[];
export type VersionFight = {
  date: number; type: number; context?: number; result: string | null; us?: Side; them?: Side;
  usFarmerTalent?: number | null; themFarmerTalent?: number | null;
  aiVersion?: { commit?: string; number?: number | null; subject?: string; version?: string } | null;
};

/**
 * Bilan d'une série de combats (`fightSet.tally`), arrondi pour l'app. `n` : combats dont les talents sont connus, seuls
 * comptés dans `observed` (victoires, nul = ½), `expected` (victoires attendues), `gap` et `margin` (marge à 95 %, 1,96
 * écart-type) ; `total` : combats au résultat connu, en `wins`, `draws`, `losses` ; `unknown` : résultat inconnu.
 */
export type VersionTally = {
  n: number; total: number; wins: number; draws: number; losses: number; unknown: number;
  observed: number; expected: number; gap: number; margin: number;
};

const r1 = (v: number) => Math.round(v * 10) / 10;

function bilan(fights: VersionFight[]): VersionTally & { variance: number } {
  const t = tally(fights);
  return {
    n: t.rated, total: t.n, wins: t.wins, draws: t.draws, losses: t.losses, unknown: t.unknown,
    observed: r1(t.score), expected: r1(t.expected), gap: r1(t.score - t.expected), margin: r1(1.96 * Math.sqrt(t.variance)),
    variance: t.variance,
  };
}

/** Exclusions de l'évolution des versions : combats de test, battle royales, combats contre l'un de nos poireaux. */
export const versionFilter = (ourNames: string[]): FightFilter => ({ since: REPRISE, withoutBattleRoyale: true, notAgainst: ourNames });

/**
 * Versions jouées par le poireau `name`, de la plus ancienne à la plus récente, et points de talent, sur des combats déjà
 * retenus (`versionFilter`) ; `excluded` : combats écartés par ces exclusions. Bilan par version : tous types (`all`), solo,
 * fermier, équipe (`equipe`, combats d'équipe seuls).
 */
export function versionsOf(fights: VersionFight[], name: string, excluded: number) {
  const kept = [...fights].sort((a, b) => a.date - b.date);
  const groups = new Map<string, { key: string; number: number | null; title: string; from: number; to: number; fights: VersionFight[] }>();
  for (const f of kept) {
    const key = versionKey(f.aiVersion);
    const g = groups.get(key) ?? {
      key, number: Number.isInteger(f.aiVersion?.number) ? (f.aiVersion!.number as number) : null,
      title: String(f.aiVersion?.version ?? f.aiVersion?.subject ?? ""), from: f.date, to: f.date, fights: [],
    };
    g.to = f.date;
    g.fights.push(f);
    groups.set(key, g);
  }
  const versions = [...groups.values()].sort((a, b) => a.from - b.from).map((g) => {
    const all = bilan(g.fights);
    const strip = ({ variance, ...t }: VersionTally & { variance: number }) => t;
    const of = (k: string) => strip(bilan(g.fights.filter((f) => kindOf(f) === k)));
    return { key: g.key, number: g.number, title: g.title.slice(0, 300), from: g.from, to: g.to,
      all: strip(all), solo: of("solo"), fermier: of("farmer"), equipe: of("team"), variance: all.variance };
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
    since: REPRISE, excluded, versions: out,
    talent: talent.filter((_, i) => i % step === 0 || i === talent.length - 1),
  };
}

/**
 * Évolution des versions d'un poireau de l'appelant depuis la reprise, après relevé des combats de son compte (sauf
 * `skipSync: true` : l'app vient de le faire ; `catchUp` vaut alors null). Pas de Claude.
 */
export const versionHistory = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 120 }, async (req) => {
  const uid = await requireMember(req);
  const db = getFirestore();
  const leeks = (await db.collection("leeks").where("ownerUid", "==", uid).get()).docs.map((d) => d.data());
  // Ordre de l'onglet Équipe : comptes par nom, puis poireaux du plus haut niveau au plus bas.
  const accountName = new Map((await db.collection("accounts").where("ownerUid", "==", uid).get()).docs
    .map((d) => [Number(d.get("farmerId") ?? d.id), String(d.get("name") ?? "")]));
  leeks.sort((a, b) => (accountName.get(Number(a.farmerId)) ?? "").localeCompare(accountName.get(Number(b.farmerId)) ?? "") ||
    Number(b.level ?? 0) - Number(a.level ?? 0));
  const leek = leeks.find((l) => l.id === Number(req.data?.leekId));
  if (!leek) return { leeks: leeks.map((l) => ({ id: l.id, name: l.name })), history: null };
  // Combats récents du compte rangés d'abord : l'historique va jusqu'au dernier combat.
  const catchUp = await catchUpAccount(uid, Number(leek.farmerId), req.data?.skipSync === true);
  const { fights, excluded } = await selectFights(uid, {
    leekName: String(leek.name), scan: MAX_FIGHTS, ...versionFilter(leeks.map((l) => String(l.name))),
  });
  return {
    leeks: leeks.map((l) => ({ id: l.id, name: l.name })),
    history: versionsOf((await withFarmerTalents(fights)) as VersionFight[], String(leek.name), excluded), catchUp,
  };
});
