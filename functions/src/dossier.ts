import {
  EnemyShields, MAX_POLICY_ITEMS, MAX_TURNS, modelItem, ModelItem, Objective, OBJECTIVES, RawEffect, RegimeMemo, turnType, TurnType,
  unmodeled,
} from "./turnModel";
import { classify, Classified, CompatTable } from "./compat";
import { obtainable, capitalProblem } from "./targets";
import { replacementProblem, usageByItem } from "./gameRules";
import { baseStat, COSTS } from "./capital";

/**
 * Dossier de décision d'un poireau (recommandations) : le serveur chiffre, Claude choisit parmi des candidats chiffrés et
 * rédige. Tour type actuel, candidats (armes et puces confondues, 10 au plus) avec leurs options d'emplacement chiffrées,
 * objets écartés par raison, effet de chaque palier de capital. Fonction pure (`buildDossier`), testée par `test/dossier.test.js`.
 * Méthode du tour type : `turnModel.ts`.
 */

export const MAX_CANDIDATES = 10;
/** Candidats sans aucun effet chiffré (boosts de PM, entraves…) gardés au plus, après les candidats chiffrés. */
const MAX_UNPRICED = 2;
/** Objets équipés dont le retrait coûte le moins, essayés comme remplacement quand tous les emplacements sont pris. */
const REPLACE_TRIES = 3;
const MAX_OPTIONS = 3;
/** Candidats chiffrés (meilleurs par famille) pour qui les autres remplacements sont essayés après le moins utile. */
const FULL_TRIES = 2 * MAX_CANDIDATES;
/** Temps de calcul accordé au chiffrage des candidats (ms) : au-delà, les objets restants sont « non évalués (délai) ». */
export const BUDGET_MS = 45_000;
/** Part dans la note d'un premier effet d'un objectif (avant nul) : sans base de comparaison, pas le plafond de +100 %. */
export const FIRST_EFFECT = 0.25;
const CAPITAL_STATS = ["strength", "wisdom", "agility", "resistance", "science", "magic", "tp", "life"];

export const LIMITS = [
  "Tour type en régime : moyenne par tour sur un cycle de tours qui se répète (recharges, durées, arme en main), chaque tour " +
    "prenant la meilleure combinaison d'usages dans ses PT. Les premiers tours d'un combat (approche, recharges initiales) " +
    "ne sont pas modélisés.",
  "Chaque objectif (dégâts, soin, bouclier absolu, bouclier relatif) est le meilleur tour pour lui seul, avec les mêmes PT : " +
    "on ne les additionne pas.",
  "Portée, ligne de vue, placement, déplacements et zone ne sont pas modélisés : un objet est supposé toucher une seule cible " +
    "à chaque usage.",
  "Dégâts nets des boucliers médians des adversaires au moment de nos coups (bouclier relatif puis absolu, à chaque coup). " +
    "Poison et séquelles ne sont pas réduits par les boucliers. Soin compté sans plafond de PV manquants.",
  "Effets non chiffrés (entraves, déplacements, invocations, vol de vie, boosts de PM, effets passifs d'arme…) : listés, " +
    "jamais comptés pour zéro en silence.",
  "Caractéristiques actuelles du poireau (équipement compris) ; dégâts de vie calculés sur ses PV max.",
  "Note d'un changement : somme des écarts relatifs par objectif, bornés à ±100 % ; un premier effet d'un objectif (rien " +
    `avant) compte pour +${Math.round(FIRST_EFFECT * 100)} %, une perte pour sa part réelle.`,
  "Remplacement : chaque objet est d'abord chiffré à la place de l'objet porté le moins utile ; les autres remplacements ne " +
    `sont essayés que pour les ${FULL_TRIES} meilleurs candidats.`,
];

type Leek = {
  level: number; stats?: Record<string, number> | null; baseStats?: Record<string, number> | null; capital?: number | null;
  weapons?: { template: number }[]; chips?: { template: number }[]; maxWeapons?: number | null; maxChips?: number | null;
};
export type DossierInput = {
  leek: Leek;
  catalog: Record<string, any>;
  inventory: any | null;
  /** Habs du compte ; null : inconnus (synchro sans session), budget non vérifié. */
  habs: number | null;
  compat: CompatTable | null;
  /** Boucliers médians des adversaires ; null : inconnus (dégâts comptés sans bouclier). */
  shields: EnemyShields | null;
  usage: ReturnType<typeof usageByItem> | null;
  /** Libellé d'un effet (« Dégâts de 15 à 20 »). */
  describe?: (e: RawEffect) => string;
  /** Temps accordé au chiffrage des candidats (ms, `BUDGET_MS` par défaut) et horloge (tests). */
  budgetMs?: number;
  clock?: () => number;
};

export type Gain = { avant: number; apres: number; delta: number; pct: number | null };
export type Gains = Partial<Record<Objective, Gain>>;
export type Option = {
  id: string; item: number; replaces: number; remplaceNom: string | null; gains: Gains;
  /** Effets de l'objet retiré que le modèle ne chiffre pas : perdus sans chiffre. */
  perteNonChiffree: string[];
};
export type Candidate = {
  id: string; type: "arme" | "puce"; kind: "weapon" | "chip"; item: number; nom: string; niveau: number;
  obtention: "inventaire" | "a-acheter"; prix: number; compatibilite: Classified["etat"]; effetsNonExploites: string[];
  effetsNonChiffres: string[]; chiffre: boolean;
  /** Objectif du plus fort gain relatif de la meilleure option ; null : aucun gain chiffré. */
  famille: Objective | null;
  options: Option[];
};

/** Part d'un écart dans la note : relative à l'avant, bornée à ±1 ; rien avant (moins de 1) : `FIRST_EFFECT`. */
export function relativeGain(x: Gain): number {
  if (x.avant < 1) return x.delta > 0 ? FIRST_EFFECT : 0;
  return Math.max(-1, Math.min(1, x.delta / x.avant));
}

/** Objectif du plus fort gain relatif (`relativeGain`). */
export function familyOf(g: Gains): Objective | null {
  let best: Objective | null = null;
  let top = 0;
  for (const [o, x] of Object.entries(g)) {
    const r = relativeGain(x!);
    if (r > top) [best, top] = [o as Objective, r];
  }
  return best;
}

const nameOf = (info: any, key: string) => String(info?.fr ?? info?.name ?? key);
const num = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : 0);
const round1 = (v: number) => Math.round(v * 10) / 10;

/** Écart entre deux tours types, objectif par objectif (seulement ceux qui changent ; les autres sont inchangés). */
export function gainsOf(before: TurnType, after: TurnType): Gains {
  const out: Gains = {};
  for (const o of OBJECTIVES) {
    const a = before[o].value;
    const b = after[o].value;
    if (Math.abs(b - a) < 0.05) continue;
    out[o] = { avant: a, apres: b, delta: round1(b - a), pct: a > 0 ? Math.round((100 * (b - a)) / a) : null };
  }
  return out;
}

/** Écarts d'un seul signe (pertes ou gains) : sert à l'apport, jamais négatif du fait du modèle. */
const signed = (g: Gains, sign: 1 | -1): Gains =>
  Object.fromEntries(Object.entries(g).filter(([, x]) => x!.delta * sign > 0)) as Gains;

/**
 * Sélection des candidats chiffrés : groupés par famille (objectif du plus fort gain relatif), chaque groupe trié par gain
 * absolu dans sa famille (meilleure option), puis pris tour à tour dans l'ordre dégâts, soin, bouclier absolu, bouclier
 * relatif. Les gains de familles différentes n'ont pas d'unité commune : aucune famille n'en évince une autre.
 */
export function selectByFamily(cands: Candidate[], max: number): Candidate[] {
  const delta = (c: Candidate) => (c.famille ? c.options[0]?.gains[c.famille]?.delta ?? 0 : 0);
  const groups = OBJECTIVES.map((o) => cands.filter((c) => c.famille === o).sort((a, b) => delta(b) - delta(a)));
  const rest = cands.filter((c) => !c.famille);
  const out: Candidate[] = [];
  for (let i = 0; out.length < max && groups.some((g) => i < g.length); i++) {
    for (const g of groups) if (i < g.length && out.length < max) out.push(g[i]);
  }
  return [...out, ...rest.slice(0, max - out.length)];
}

/** Note d'un changement : somme des parts de chaque écart (`relativeGain`), sans unité commune entre objectifs. */
export function scoreOf(g: Gains): number {
  return Object.values(g).reduce((s, x) => s + relativeGain(x!), 0);
}

/** Effets d'un objet en clair, avec les effets que l'IA n'exploite pas retirés du modèle. */
function prepared(key: string, info: any, compat: CompatTable | null, describe: (e: RawEffect) => string) {
  const kind: "weapon" | "chip" = info?.kind === "weapon" ? "weapon" : "chip";
  const id = Number(key.split("_")[1]);
  const effects: RawEffect[] = Array.isArray(info?.effects) ? info.effects : [];
  const c = classify(kind, id, effects, compat);
  const model: ModelItem = modelItem(key, info);
  model.effects = c.etat === "non-joue" ? [] : effects.filter((_, i) => c.exploite[i]);
  const u = unmodeled(model);
  const passives: RawEffect[] = Array.isArray(info?.passiveEffects) ? info.passiveEffects : [];
  const nonChiffres = [
    ...model.effects.filter((e) => u.effets.includes(Number(e.id))).map(describe),
    ...passives.map((e) => `passif : ${describe(e)}`),
    ...(u.raison && model.effects.length ? [u.raison] : []),
  ];
  const chiffre = model.effects.some((e) => !u.effets.includes(Number(e.id))) && !u.raison;
  return { kind, id, model, compat: c, nonChiffres, chiffre };
}

const OBJECTIVE_NAMES: Record<Objective, string> = {
  degats: "dégâts", soin: "soin", bouclierAbsolu: "bouclier absolu", bouclierRelatif: "bouclier relatif",
};

/**
 * Dossier de décision. `tourActuel` : tour type de l'équipement porté ; `candidats` : 10 au plus, triés par note du meilleur
 * changement (candidats sans effet chiffré à la fin) ; `ecartes` : objets non retenus par raison ; `capital` : effet des paliers.
 * Coût borné : régimes mis en commun (`RegimeMemo`), un seul remplacement essayé d'abord, échéance `budgetMs`.
 */
export function buildDossier(input: DossierInput) {
  const { leek, catalog, compat } = input;
  const clock = input.clock ?? Date.now;
  const deadline = clock() + (input.budgetMs ?? BUDGET_MS);
  const describe = input.describe ?? ((e: RawEffect) => `effet n°${num(e.id)}`);
  const stats = leek.stats ?? {};
  const shields = input.shields ?? { absolu: 0, relatif: 0 };
  const worn: Record<"weapon" | "chip", string[]> = {
    weapon: (leek.weapons ?? []).map((w) => `weapon_${w.template}`),
    chip: (leek.chips ?? []).map((c) => `chip_${c.template}`),
  };
  const prep = new Map<string, ReturnType<typeof prepared>>();
  const get = (key: string) => {
    let p = prep.get(key);
    if (!p) prep.set(key, (p = prepared(key, catalog[key], compat, describe)));
    return p;
  };
  const allWorn = [...worn.weapon, ...worn.chip];
  const memo: RegimeMemo = new Map();
  const tt = (keys: string[], s = stats) => turnType(keys.map((k) => get(k).model), s, shields, memo);
  const base = tt(allWorn);
  const limites = [...LIMITS];

  // Retrait de chaque objet porté : pertes au tour type (les moins utiles sont les remplacements essayés) et apport. Un retrait
  // qui « augmente » un objectif est une limite du modèle (usages choisis tour par tour, 5 objets de boost) : compté nul.
  const without = new Map(allWorn.map((k) => [k, tt(allWorn.filter((x) => x !== k))]));
  const removal = new Map(allWorn.map((k) => [k, scoreOf(signed(gainsOf(base, without.get(k)!), -1))]));
  const notMonotone = allWorn.filter((k) => Object.keys(signed(gainsOf(without.get(k)!, base), -1)).length);
  if (notMonotone.length) {
    limites.push(`Retirer ${notMonotone.map((k) => nameOf(catalog[k], k)).join(", ")} ne baisse pas tous les objectifs du ` +
      "tour type modélisé : l'apport de cet objet y est compté nul (usages choisis tour par tour, 5 objets de boost au plus).");
  }
  const slots = { weapon: leek.maxWeapons, chip: leek.maxChips };
  const free = (kind: "weapon" | "chip") => (typeof slots[kind] === "number" ? Math.max(0, slots[kind]! - worn[kind].length) : null);

  const ecartes = { niveau: 0, nonObtenable: 0, tropCher: 0, nonJoue: 0, sansGain: 0, garde: 0, horsSelection: 0, nonEvalues: 0 };
  type Pending = { cand: Candidate; key: string; chiffre: boolean; targets: (string | null)[] };
  const pending: Pending[] = [];
  for (const [key, info] of Object.entries(catalog)) {
    if (info?.kind !== "weapon" && info?.kind !== "chip") continue;
    const kind: "weapon" | "chip" = info.kind;
    if (worn[kind].includes(key)) continue;
    const id = Number(key.split("_")[1]);
    if (typeof info.level !== "number" || info.level > leek.level) { ecartes.niveau++; continue; }
    const how = obtainable(kind, id, info, input.inventory);
    if (!how) { ecartes.nonObtenable++; continue; }
    const prix = how === "inventaire" ? 0 : typeof info.price === "number" ? info.price : null;
    if (prix == null) { ecartes.nonObtenable++; continue; }
    if (input.habs != null && prix > input.habs) { ecartes.tropCher++; continue; }
    const p = get(key);
    if (p.compat.etat === "non-joue") { ecartes.nonJoue++; continue; }
    // Emplacement libre : ajout ; sinon remplacement des objets portés les moins utiles, garde du remplacement respectée.
    const targets = free(kind) !== 0 ? [null]
      : [...worn[kind]].sort((a, b) => removal.get(b)! - removal.get(a)! || (a < b ? -1 : 1)).filter((r) => !replacementProblem(
        { key: r, name: nameOf(catalog[r], r), info: catalog[r] }, { name: nameOf(info, key), info }, input.usage, stats,
      )).slice(0, REPLACE_TRIES);
    if (!targets.length) { ecartes.garde++; continue; }
    pending.push({
      key, chiffre: p.chiffre, targets,
      cand: {
        id: "", type: kind === "weapon" ? "arme" : "puce", kind, item: id, nom: nameOf(info, key), niveau: info.level,
        obtention: how, prix, compatibilite: p.compat.etat,
        effetsNonExploites: p.compat.nonExploites.map((e) => `${e.nom} : ${e.raison}`),
        effetsNonChiffres: p.nonChiffres, chiffre: p.chiffre, famille: null, options: [],
      },
    });
  }
  const optionOf = (x: Pending, r: string | null): Option => ({
    id: "", item: x.cand.item, replaces: r ? Number(r.split("_")[1]) : 0, remplaceNom: r ? nameOf(catalog[r], r) : null,
    gains: x.chiffre ? gainsOf(base, tt([...allWorn.filter((k) => k !== r), x.key])) : {}, perteNonChiffree: r ? get(r).nonChiffres : [],
  });
  const setOptions = (x: Pending, opts: Option[]) => {
    x.cand.options = opts.map((o) => ({ o, s: scoreOf(o.gains) })).sort((a, b) => b.s - a.s).slice(0, MAX_OPTIONS).map((y) => y.o);
    x.cand.famille = familyOf(x.cand.options[0].gains);
  };
  // Chiffrage, objets de plus haut niveau d'abord : un seul remplacement (le moins utile), dans le temps accordé.
  pending.sort((a, b) => b.cand.niveau - a.cand.niveau || (a.key < b.key ? -1 : 1));
  const priced: Pending[] = [];
  const unpriced: Candidate[] = [];
  for (const x of pending) {
    if (!x.chiffre) {
      if (!x.cand.effetsNonChiffres.length) { ecartes.sansGain++; continue; }
      setOptions(x, x.targets.map((r) => optionOf(x, r)));
      unpriced.push(x.cand);
      continue;
    }
    if (clock() > deadline) { ecartes.nonEvalues++; continue; }
    setOptions(x, [optionOf(x, x.targets[0])]);
    if (!(scoreOf(x.cand.options[0].gains) > 1e-9) && !x.cand.effetsNonChiffres.length) { ecartes.sansGain++; continue; }
    priced.push(x);
  }
  // Autres remplacements pour les meilleurs candidats seulement.
  const byCand = new Map(priced.map((x) => [x.cand, x]));
  let lateOptions = 0;
  for (const c of selectByFamily(priced.map((x) => x.cand), FULL_TRIES)) {
    const x = byCand.get(c)!;
    if (x.targets.length < 2) continue;
    if (clock() > deadline) { lateOptions++; continue; }
    setOptions(x, [...x.cand.options, ...x.targets.slice(1).map((r) => optionOf(x, r))]);
  }
  if (ecartes.nonEvalues) {
    limites.push(`Temps de calcul dépassé (${Math.round((input.budgetMs ?? BUDGET_MS) / 1000)} s) : ${ecartes.nonEvalues} ` +
      "objet(s) accessible(s), des plus bas niveaux, non évalué(s) ; ils peuvent valoir mieux que les candidats proposés.");
  }
  if (lateOptions) limites.push(`Temps de calcul dépassé : pour ${lateOptions} candidat(s), seul le remplacement de l'objet le moins utile est chiffré.`);
  // Faute de chiffre, les candidats non chiffrés passent après, du plus haut niveau au plus bas.
  unpriced.sort((a, b) => b.niveau - a.niveau);
  const keepUnpriced = Math.min(MAX_UNPRICED, unpriced.length);
  const kept = [...selectByFamily(priced.map((x) => x.cand), MAX_CANDIDATES - keepUnpriced), ...unpriced.slice(0, keepUnpriced)];
  ecartes.horsSelection = priced.length + unpriced.length - kept.length;
  kept.forEach((c, i) => {
    c.id = `c${i + 1}`;
    c.options.forEach((o, j) => (o.id = `c${i + 1}-${j + 1}`));
  });
  const total = Object.values(ecartes).reduce((a, b) => a + b, 0);
  const LABEL: Record<keyof typeof ecartes, string> = {
    niveau: "niveau trop haut", nonObtenable: "ni dans l'inventaire ni au marché", tropCher: "trop chers pour les habs du compte",
    nonJoue: "jamais lancés par l'IA", sansGain: "sans gain au tour type", garde: "remplacement refusé par la garde",
    horsSelection: `hors des ${MAX_CANDIDATES} meilleurs`, nonEvalues: "non évalués (délai)",
  };
  const texte = `${total} objets écartés : ` + (Object.entries(ecartes).filter(([, n]) => n)
    .map(([k, n]) => `${n} ${LABEL[k as keyof typeof ecartes]}`).join(", ") || "aucun");

  const equipement = allWorn.map((k) => {
    const p = get(k);
    return {
      cle: k, nom: nameOf(catalog[k], k), compatibilite: p.compat.etat,
      ...(p.compat.etat === "non-joue" ? { jamaisLance: p.compat.raison } : {}),
      ...(p.compat.nonExploites.length ? { effetsNonExploites: p.compat.nonExploites.map((e) => e.nom) } : {}),
      ...(p.nonChiffres.length ? { effetsNonChiffres: p.nonChiffres } : {}),
      // Ce que l'objet apporte au tour type : écart entre l'équipement sans lui et avec lui, jamais négatif.
      apport: signed(gainsOf(without.get(k)!, base), 1),
    };
  });
  for (const o of OBJECTIVES) {
    const r = base[o];
    if (r.boostsIgnores) {
      limites.push(`Plus de ${MAX_POLICY_ITEMS} objets de boost utiles aux ${OBJECTIVE_NAMES[o]} : ` +
        `${r.boostsIgnores.map((k) => nameOf(catalog[k], k)).join(", ")} hors du calcul (les ${MAX_POLICY_ITEMS} dont le boost seul ` +
        "rapporte le plus sont gardés) ; leur apport est sous-estimé.");
    }
    if (r.sansCycle) {
      limites.push(`${OBJECTIVE_NAMES[o][0].toUpperCase()}${OBJECTIVE_NAMES[o].slice(1)} : aucun cycle de tours trouvé en ` +
        `${MAX_TURNS} tours ; moyenne des tours simulés, hors mise en route.`);
    }
  }
  const plan = (o: Objective) => Object.entries(base[o].uses).map(([k, u]) => ({ objet: nameOf(catalog[k], k), parTour: u }));
  const capital = capitalEffects(leek, (s) => tt(allWorn, s), base);
  if ([...memo.values()].some((r) => r.sansCycle) && !OBJECTIVES.some((o) => base[o].sansCycle)) {
    limites.push(`Pour certains équipements comparés, aucun cycle de tours trouvé en ${MAX_TURNS} tours : moyenne des tours simulés.`);
  }
  return {
    schema: 1,
    tourActuel: {
      ...Object.fromEntries(OBJECTIVES.map((o) => [o, base[o].value])) as Record<Objective, number>,
      pt: num(stats.tp),
      plans: Object.fromEntries(OBJECTIVES.filter((o) => base[o].value > 0).map((o) => [o, plan(o)])),
    },
    equipement,
    emplacementsLibres: { armes: free("weapon"), puces: free("chip") },
    boucliersAdverses: input.shields ? { ...input.shields, source: "médiane des adversaires rencontrés" }
      : { absolu: 0, relatif: 0, source: "inconnus : dégâts comptés sans bouclier adverse" },
    habs: input.habs,
    candidats: kept,
    ecartes: { ...ecartes, total, texte },
    capital,
    limites,
  };
}

export type Dossier = ReturnType<typeof buildDossier>;

/** Coût et gain d'un palier de capital : `capital` au plus dépensé sur `stat` déjà augmentée de `added` (tout le capital). */
export function allIn(stat: string, added: number, capital: number): { cost: number; gain: number } {
  const steps = COSTS[stat];
  let cost = 0;
  let gain = 0;
  for (;;) {
    let i = 0;
    while (i < steps.length && steps[i][0] <= added + gain) i++;
    const s = steps[i === 0 ? 0 : i - 1];
    if (cost + s[1] > capital) return { cost, gain };
    cost += s[1];
    gain += s[2];
  }
}

/**
 * Effet du capital sur le tour type : pour chaque caractéristique qui le change (et la vie), le plus petit palier et tout le
 * capital libre, coûts croissants des paliers compris (`capital.ts`). `cible` : gain exact accepté par la vérification.
 */
function capitalEffects(leek: Leek, at: (s: Record<string, number>) => TurnType, base: TurnType) {
  const problem = capitalProblem({ level: leek.level, capital: leek.capital, baseStats: leek.baseStats });
  const capital = num(leek.capital);
  if (problem) return { libre: leek.capital ?? null, utilisable: false, raison: problem, paliers: [], sansEffet: [], inaccessibles: [] };
  const paliers: any[] = [];
  const sansEffet: string[] = [];
  const inaccessibles: string[] = [];
  for (const stat of CAPITAL_STATS) {
    const added = num(leek.baseStats![stat] ?? baseStat(stat, leek.level)) - baseStat(stat, leek.level);
    const first = allIn(stat, added, Math.min(capital, stepCost(stat, added)));
    const all = allIn(stat, added, capital);
    const seen = new Set<number>();
    for (const p of [first, all]) {
      if (!p.gain || seen.has(p.gain)) continue;
      seen.add(p.gain);
      const g = gainsOf(base, at({ ...(leek.stats ?? {}), [stat]: num(leek.stats?.[stat]) + p.gain }));
      const useful = Object.values(g).some((x) => x!.delta !== 0);
      if (!useful && stat !== "life") continue;
      paliers.push({
        stat, gain: p.gain, cout: p.cost, gains: g, ...(stat === "life" ? { pv: p.gain } : {}),
        degatsParCapital: g.degats ? round1(g.degats.delta / p.cost) : null, cible: { stat, gain: p.gain },
      });
    }
    if (!seen.size) inaccessibles.push(stat);
    else if (!paliers.some((x) => x.stat === stat)) sansEffet.push(stat);
  }
  return { libre: capital, utilisable: true, paliers, sansEffet, inaccessibles };
}

/** Coût du plus petit palier de `stat` à partir de `added` points ajoutés. */
function stepCost(stat: string, added: number): number {
  const steps = COSTS[stat];
  let i = 0;
  while (i < steps.length && steps[i][0] <= added) i++;
  return steps[i === 0 ? 0 : i - 1][1];
}

/** Effet sur le tour type d'une répartition de capital vérifiée (`gains` : caractéristique → points). */
export function capitalGains(input: DossierInput, gains: Record<string, number>): Gains {
  const describe = input.describe ?? ((e: RawEffect) => `effet n°${num(e.id)}`);
  const keys = [...(input.leek.weapons ?? []).map((w) => `weapon_${w.template}`), ...(input.leek.chips ?? []).map((c) => `chip_${c.template}`)];
  const models = keys.map((k) => prepared(k, input.catalog[k], input.compat, describe).model);
  const shields = input.shields ?? { absolu: 0, relatif: 0 };
  const stats = input.leek.stats ?? {};
  const after = { ...stats };
  for (const [s, g] of Object.entries(gains)) after[s] = num(after[s]) + g;
  return gainsOf(turnType(models, stats, shields), turnType(models, after, shields));
}
