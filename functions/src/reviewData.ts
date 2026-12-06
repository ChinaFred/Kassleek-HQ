import { classifyCut, reloadTurn } from "./cuts";

/**
 * Données de la revue des combats (J12), en fonctions pures : verdict Elo d'une version et réduction des journaux de l'IA
 * (`fight/get-logs`) aux lignes de décision. Méthode : `docs/etude-revue-combats.md`.
 */

type Side = { talent?: number | null }[];
export type EloFight = { result: string | null; us?: Side; them?: Side };

const mean = (s: Side | undefined) => {
  const t = (s ?? []).map((l) => l.talent).filter((x): x is number => typeof x === "number");
  return t.length ? t.reduce((a, b) => a + b, 0) / t.length : null;
};

/** Fonction d'erreur (Abramowitz-Stegun 7.1.26, erreur < 1,5e-7). */
function erf(x: number) {
  const s = Math.sign(x);
  const a = Math.abs(x);
  const t = 1 / (1 + 0.3275911 * a);
  const y = 1 - ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * Math.exp(-a * a);
  return s * y;
}

/**
 * Score observé (victoire 1, nul 0,5) face au score attendu par la formule Elo sur le talent moyen de chaque camp avant le
 * combat, et probabilité que le hasard explique un écart au moins aussi grand (loi normale, bilatéral). Combats sans
 * talent connu ignorés.
 */
export function eloVerdict(fights: EloFight[]) {
  let n = 0, observed = 0, expected = 0, variance = 0;
  for (const f of fights) {
    const a = mean(f.us), b = mean(f.them);
    if (a == null || b == null || !["win", "draw", "loss"].includes(f.result ?? "")) continue;
    const e = 1 / (1 + 10 ** ((b - a) / 400));
    n++;
    expected += e;
    variance += e * (1 - e);
    observed += f.result === "win" ? 1 : f.result === "draw" ? 0.5 : 0;
  }
  const gap = observed - expected;
  const z = variance > 0 ? gap / Math.sqrt(variance) : 0;
  const chance = variance > 0 ? 1 - erf(Math.abs(z) / Math.SQRT2) : 1;
  const r = (v: number, d = 1) => Math.round(v * 10 ** d) / 10 ** d;
  return { n, observed: r(observed), expected: r(expected), gap: r(gap), chance: r(chance, 2) };
}

/** Journal brut de `fight/get-logs` : `{fermier: {action: [[entité, type, texte], …]}}`. */
export type RawLogs = Record<string, Record<string, [number, number, string][]>>;

/** Lignes de décision gardées pour Claude (le reste du journal ne sert pas la revue ou pèse trop). */
const KEEP = [/^\[History\]/, /^\[Book\] chosen/, /^\[Book\] unchosen with more damage/, /^\[Book\] danger by enemy/, /^\[Threat\]/, /^Version :/];

/**
 * Réduit le journal d'un combat aux lignes de décision, tour par tour (une ligne `[History] T<n>` ferme un tour), chaque ligne
 * coupée à `width` caractères, le tout à `budget` caractères au plus (les derniers tours sont gardés en priorité : la défaite
 * s'y joue). Compte aussi, selon `classifyCut`, les recherches écourtées (l'IA tient son budget : normal) et les coupures du
 * jeu vues par le journal (rechargement du module ; une par entité et par tour, les actions AI_ERROR ne sont pas lues ici).
 */
export function reduceLogs(raw: RawLogs | null | undefined, budget = 9000, width = 170) {
  const lines: string[] = [];
  let searchCuts = 0;
  const reloads = new Set<string>();
  let version: string | null = null;
  for (const farmer of Object.values(raw ?? {})) {
    const actions = Object.keys(farmer).map(Number).sort((a, b) => a - b);
    for (const a of actions) {
      for (const entry of farmer[String(a)] ?? []) {
        const text = String(entry?.[2] ?? "").trim();
        const kind = classifyCut(text);
        if (kind === "ecourtee") searchCuts++;
        else if (kind === "jeu") reloads.add(`${entry[0]}:${reloadTurn(text) ?? a}`);
        if (text.startsWith("Version :")) {
          version ??= text.slice(0, 120);
          continue;
        }
        if (KEEP.some((re) => re.test(text))) lines.push(`e${entry[0]} ${text.slice(0, width)}`);
      }
    }
  }
  let size = 0;
  const kept: string[] = [];
  for (let i = lines.length - 1; i >= 0; i--) {
    size += lines[i].length + 1;
    if (size > budget) break;
    kept.unshift(lines[i]);
  }
  return { version, searchCuts, gameCuts: reloads.size, truncated: kept.length < lines.length, lines: kept };
}
