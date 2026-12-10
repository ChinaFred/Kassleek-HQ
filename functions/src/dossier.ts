import { EnemyShields, modelItem, ModelItem, Objective, OBJECTIVES, RawEffect, turnType, TurnType, unmodeled } from "./turnModel";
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

/** Objectif du plus fort gain relatif (avant nul : gain compté comme +100 %). */
export function familyOf(g: Gains): Objective | null {
  let best: Objective | null = null;
  let top = 0;
  for (const [o, x] of Object.entries(g)) {
    const r = x!.delta / Math.max(1, x!.avant);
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

/** Note d'un changement : somme des écarts relatifs bornés à ±1 par objectif (sans unité commune entre objectifs). */
export function scoreOf(g: Gains): number {
  return Object.values(g).reduce((s, x) => s + Math.max(-1, Math.min(1, x!.delta / Math.max(1, x!.avant))), 0);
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

/**
 * Dossier de décision. `tourActuel` : tour type de l'équipement porté ; `candidats` : 10 au plus, triés par note du meilleur
 * changement (candidats sans effet chiffré à la fin) ; `ecartes` : objets non retenus par raison ; `capital` : effet des paliers.
 */
export function buildDossier(input: DossierInput) {
  const { leek, catalog, compat } = input;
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
  const tt = (keys: string[], s = stats) => turnType(keys.map((k) => get(k).model), s, shields);
  const base = tt(allWorn);

  // Retrait de chaque objet porté : ce qu'il rapporte au tour type (les moins utiles sont les remplacements essayés).
  const removal = new Map<string, number>(allWorn.map((k) => [k, scoreOf(gainsOf(base, tt(allWorn.filter((x) => x !== k))))]));
  const slots = { weapon: leek.maxWeapons, chip: leek.maxChips };
  const free = (kind: "weapon" | "chip") => (typeof slots[kind] === "number" ? Math.max(0, slots[kind]! - worn[kind].length) : null);

  const ecartes = { niveau: 0, nonObtenable: 0, tropCher: 0, nonJoue: 0, sansGain: 0, garde: 0, horsSelection: 0 };
  const priced: Candidate[] = [];
  const unpriced: Candidate[] = [];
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
      : [...worn[kind]].sort((a, b) => removal.get(b)! - removal.get(a)!).filter((r) => !replacementProblem(
        { key: r, name: nameOf(catalog[r], r), info: catalog[r] }, { name: nameOf(info, key), info }, input.usage, stats,
      )).slice(0, REPLACE_TRIES);
    if (!targets.length) { ecartes.garde++; continue; }
    const cand: Candidate = {
      id: "", type: kind === "weapon" ? "arme" : "puce", kind, item: id, nom: nameOf(info, key), niveau: info.level,
      obtention: how, prix, compatibilite: p.compat.etat,
      effetsNonExploites: p.compat.nonExploites.map((e) => `${e.nom} : ${e.raison}`),
      effetsNonChiffres: p.nonChiffres, chiffre: p.chiffre, famille: null, options: [],
    };
    const opts = targets.map((r) => {
      const g = p.chiffre ? gainsOf(base, tt([...allWorn.filter((x) => x !== r), key])) : {};
      const lost = r ? get(r).nonChiffres : [];
      return { o: { id: "", item: id, replaces: r ? Number(r.split("_")[1]) : 0, remplaceNom: r ? nameOf(catalog[r], r) : null, gains: g, perteNonChiffree: lost }, s: scoreOf(g) };
    }).sort((a, b) => b.s - a.s).slice(0, MAX_OPTIONS);
    cand.options = opts.map((x) => x.o);
    cand.famille = familyOf(opts[0].o.gains);
    if (p.chiffre) {
      if (!(opts[0].s > 1e-9) && !p.nonChiffres.length) { ecartes.sansGain++; continue; }
      priced.push(cand);
    } else if (p.nonChiffres.length) unpriced.push(cand);
    else ecartes.sansGain++;
  }
  // Faute de chiffre, les candidats non chiffrés passent après, du plus haut niveau au plus bas.
  unpriced.sort((a, b) => b.niveau - a.niveau);
  const keepUnpriced = Math.min(MAX_UNPRICED, unpriced.length);
  const kept = [...selectByFamily(priced, MAX_CANDIDATES - keepUnpriced), ...unpriced.slice(0, keepUnpriced)];
  ecartes.horsSelection = priced.length + unpriced.length - kept.length;
  kept.forEach((c, i) => {
    c.id = `c${i + 1}`;
    c.options.forEach((o, j) => (o.id = `c${i + 1}-${j + 1}`));
  });
  const total = Object.values(ecartes).reduce((a, b) => a + b, 0);
  const LABEL: Record<keyof typeof ecartes, string> = {
    niveau: "niveau trop haut", nonObtenable: "ni dans l'inventaire ni au marché", tropCher: "trop chers pour les habs du compte",
    nonJoue: "jamais lancés par l'IA", sansGain: "sans gain au tour type", garde: "remplacement refusé par la garde",
    horsSelection: `hors des ${MAX_CANDIDATES} meilleurs`,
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
      // Ce que l'objet apporte au tour type : écart entre l'équipement sans lui et avec lui.
      apport: gainsOf(tt(allWorn.filter((x) => x !== k)), base),
    };
  });
  const plan = (o: Objective) => Object.entries(base[o].uses).map(([k, u]) => ({ objet: nameOf(catalog[k], k), parTour: u }));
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
    capital: capitalEffects(leek, (s) => tt(allWorn, s), base),
    limites: LIMITS,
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
