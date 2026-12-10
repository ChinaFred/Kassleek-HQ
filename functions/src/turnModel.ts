import { CRITICAL_FACTOR } from "./gameRules";

/**
 * Tour type « en régime » d'un poireau (dossier de décision des recommandations) : dégâts, soin et boucliers moyens par tour
 * que peut produire un équipement, avec les caractéristiques du poireau. Fonctions pures, testées par `test/turnModel.test.js`.
 *
 * Formules du moteur officiel (leek-wars-generator, `effect/Effect*.java`), en valeur moyenne : jet uniforme entre 0 et 1,
 * critique de probabilité agilité/1000 et de facteur 1,3 sur tous les effets de l'objet.
 * - Dégâts (1) : (v1 + jet·v2) × (1 + max(0, force)/100) ; dégâts de vie (28) : (v1 + jet·v2)/100 × vie du lanceur. Puis, à
 *   chaque coup, bouclier relatif puis absolu de la cible : d × (1 − relatif/100) − absolu, au moins 0.
 * - Poison (13) : × (1 + max(0, magie)/100), à chaque tour de sa durée, sans bouclier. Séquelles (25) : × (1 + science/100),
 *   une fois au lancer puis à chaque tour de sa durée, sans bouclier.
 * - Soin (2, périodique si durée > 0), vitalité (12) : × (1 + sagesse/100) ; soin brut (57) : critique seul.
 * - Boucliers absolu (6) et relatif (5) : × (1 + résistance/100) pendant leur durée ; bruts (37, 54) : critique seul.
 * - Boosts sur soi (force, agilité, résistance, sagesse, magie, science, PT ; 3, 4, 8, 21, 22 : × (1 + science/100), bruts :
 *   critique seul) : ils changent les caractéristiques des usages qui suivent, pendant leur durée.
 * - Recharge N ≥ 1 : un usage tous les N tours (relevé sur un vrai combat : recharge 1 = chaque tour) ; -1 : une fois par
 *   combat, hors régime. Usages par tour : `max_uses` (-1 : sans limite). Prendre une autre arme en main : 1 PT.
 * - Un effet à durée non cumulable relancé remplace le précédent du même objet : seule la durée ajoutée compte.
 * - Un objet qui fait des dégâts à l'ennemi est lancé sur lui : ses soins qui atteignent l'ennemi le soignent (retranchés des
 *   dégâts), ses boucliers et boosts qui l'atteignent ne nous servent pas. Seuls les effets « sur le lanceur » restent à nous.
 *
 * Méthode : pour chaque objectif séparément, chaque tour choisit la combinaison d'usages qui rapporte le plus (sac à dos sur les
 * PT, usages bornés par tour et par recharge), les boosts étant tenus actifs selon une politique essayée parmi toutes (au plus
 * 32) ; la simulation continue jusqu'à retrouver un état déjà vu (recharges, durées restantes, arme en main) et rend la moyenne
 * exacte sur ce cycle : c'est le régime. Une durée de -1 (tout le combat) compte pour 100 tours.
 * Non modélisé : portée, ligne de vue, placement, zone (une seule cible), premiers tours (approche, recharges initiales),
 * plafond du soin aux PV manquants, effets non listés (rendus dans `nonChiffres`).
 */

export type Objective = "degats" | "soin" | "bouclierAbsolu" | "bouclierRelatif";
export const OBJECTIVES: readonly Objective[] = ["degats", "soin", "bouclierAbsolu", "bouclierRelatif"];

export type RawEffect = { id?: unknown; value1?: unknown; value2?: unknown; turns?: unknown; targets?: unknown; modifiers?: unknown };
/** Objet équipable vu par le modèle : `key` du catalogue (`weapon_<id>`, `chip_<id>`). */
export type ModelItem = {
  key: string; kind: "weapon" | "chip"; cost: number | null; cooldown: number | null; maxUses: number | null;
  effects: RawEffect[]; passiveEffects?: RawEffect[];
};
/** Boucliers de la cible au moment des coups : absolu (PV retirés par coup), relatif (%). */
export type EnemyShields = { absolu: number; relatif: number };
export type Stats = Record<string, number>;

type Scale = "strength" | "wisdom" | "agility" | "resistance" | "science" | "magic" | "tp" | "life";
type Mode = "instant" | "ticks" | "instant+ticks" | "duration" | "heal";
type EffectRule = { buff?: undefined; obj: Objective; scale: Scale | null; mode: Mode; side: "enemy" | "ally"; floor0?: boolean; shielded?: boolean };
type BuffRule = { buff: Scale; scale: "science" | null };

const E = (obj: Objective, scale: Scale | null, mode: Mode, side: "enemy" | "ally", x: Partial<EffectRule> = {}): EffectRule =>
  ({ obj, scale, mode, side, ...x });
const B = (buff: Scale, scale: "science" | null): BuffRule => ({ buff, scale });

/** Types d'effets chiffrés (identifiants du moteur) ; tout autre type est « non chiffré ». */
export const EFFECT_RULES: Record<number, EffectRule | BuffRule> = {
  1: E("degats", "strength", "instant", "enemy", { floor0: true, shielded: true }),
  28: E("degats", "life", "instant", "enemy", { shielded: true }),
  13: E("degats", "magic", "ticks", "enemy", { floor0: true }),
  25: E("degats", "science", "instant+ticks", "enemy"),
  2: E("soin", "wisdom", "heal", "ally"),
  12: E("soin", "wisdom", "instant", "ally"),
  57: E("soin", null, "instant", "ally"),
  6: E("bouclierAbsolu", "resistance", "duration", "ally"),
  37: E("bouclierAbsolu", null, "duration", "ally"),
  5: E("bouclierRelatif", "resistance", "duration", "ally"),
  54: E("bouclierRelatif", null, "duration", "ally"),
  3: B("strength", "science"), 38: B("strength", null),
  4: B("agility", "science"), 41: B("agility", null),
  21: B("resistance", "science"), 42: B("resistance", null),
  22: B("wisdom", "science"), 44: B("wisdom", null),
  39: B("magic", null), 40: B("science", null),
  8: B("tp", "science"), 32: B("tp", null),
};

/** Caractéristiques dont un boost change chaque objectif (les PT, l'agilité et la science : tous). */
const BUFF_MATTERS: Record<Objective, Scale[]> = {
  degats: ["strength", "magic", "science", "agility", "tp"],
  soin: ["wisdom", "science", "agility", "tp"],
  bouclierAbsolu: ["resistance", "science", "agility", "tp"],
  bouclierRelatif: ["resistance", "science", "agility", "tp"],
};

/** Durée retenue pour un effet de tout le combat (-1). */
const PERMANENT = 100;
const MAX_TURNS = 3000;
const MAX_POLICY_ITEMS = 5;
const TARGET_ENEMIES = 1;
const TARGET_ALLIES = 2;
const TARGET_CASTER = 4;
const MOD_STACKABLE = 1;
const MOD_ON_CASTER = 4;

const num = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : 0);
const round1 = (v: number) => Math.round(v * 10) / 10;
const turnsOf = (e: RawEffect) => (num(e.turns) === -1 ? PERMANENT : Math.max(0, num(e.turns)));

/** L'effet atteint-il le camp voulu ? Cibles absentes (0) : oui. Un effet « sur le lanceur » ne touche pas l'ennemi. */
function reaches(e: RawEffect, side: "enemy" | "ally" | "self"): boolean {
  const t = num(e.targets);
  const onCaster = (num(e.modifiers) & MOD_ON_CASTER) !== 0;
  if (!t) return true;
  if (side === "enemy") return (t & TARGET_ENEMIES) !== 0 && !onCaster;
  if (side === "self") return (t & TARGET_CASTER) !== 0 || onCaster;
  return (t & (TARGET_ALLIES | TARGET_CASTER)) !== 0 || onCaster;
}

const critChance = (stats: Stats) => Math.min(1, Math.max(0, num(stats.agility) / 1000));

function multiplier(scale: Scale | "science" | null, stats: Stats, floor0 = false): number {
  if (scale == null) return 1;
  if (scale === "life") return num(stats.life) / 100;
  const s = num(stats[scale]);
  return 1 + (floor0 ? Math.max(0, s) : s) / 100;
}

/**
 * Dégâts moyens d'un coup (v1 + jet·v2) × `mult`, après les boucliers de la cible, critique moyen compris :
 * E[max(0, x)] pour x uniforme entre la valeur au jet 0 et au jet 1.
 */
export function expectedHit(v1: number, v2: number, mult: number, shields: EnemyShields, crit: number): number {
  const keep = Math.max(0, 1 - shields.relatif / 100);
  const one = (k: number) => {
    const a = v1 * k * keep - shields.absolu;
    const b = (v1 + v2) * k * keep - shields.absolu;
    const hi = Math.max(a, b);
    const lo = Math.min(a, b);
    if (hi <= 0) return 0;
    if (lo >= 0) return (a + b) / 2;
    return (hi * hi) / (2 * (hi - lo));
  };
  return (1 - crit) * one(mult) + crit * one(mult * CRITICAL_FACTOR);
}

/** Part d'un objet pour un objectif, aux caractéristiques `stats` : valeur instantanée par usage, effets à durée, boosts. */
type Slot = { value: number; turns: number; stack: boolean };
type Buff = { stat: Scale; value: number; turns: number };
type Part = { instant: number; slots: Slot[]; buffs: Buff[] };

function partOf(item: ModelItem, obj: Objective, stats: Stats, shields: EnemyShields): Part {
  const crit = critChance(stats);
  const critMean = 1 + (CRITICAL_FACTOR - 1) * crit;
  const part: Part = { instant: 0, slots: [], buffs: [] };
  const effects = item.effects ?? [];
  // Objet visé sur l'ennemi (il lui fait des dégâts) : ses soins, boucliers et boosts qui atteignent l'ennemi profitent à la cible.
  const aimedAtEnemy = effects.some((e) => {
    const r = EFFECT_RULES[num(e.id)];
    return r && !r.buff && r.side === "enemy" && reaches(e, "enemy");
  });
  const onEnemy = (e: RawEffect) => aimedAtEnemy && (num(e.modifiers) & MOD_ON_CASTER) === 0 &&
    (!num(e.targets) || (num(e.targets) & TARGET_ENEMIES) !== 0);
  for (const e of effects) {
    const rule = EFFECT_RULES[num(e.id)];
    if (!rule) continue;
    const v1 = num(e.value1);
    const v2 = num(e.value2);
    if (rule.buff) {
      if (onEnemy(e) || !reaches(e, "self") || turnsOf(e) === 0) continue;
      part.buffs.push({ stat: rule.buff, value: Math.max(0, (v1 + v2 / 2) * multiplier(rule.scale, stats) * critMean), turns: turnsOf(e) });
      continue;
    }
    if (rule.side === "ally" && onEnemy(e)) {
      // Soin rendu à la cible d'une arme de dégâts : retranché des dégâts (moteur : sagesse du lanceur). Bouclier : ignoré.
      if (obj === "degats" && rule.obj === "soin") {
        const heal = Math.max(0, (v1 + v2 / 2) * multiplier(rule.scale, stats) * critMean);
        part.instant -= rule.mode === "heal" && turnsOf(e) > 0 ? heal * turnsOf(e) : heal;
      }
      continue;
    }
    if (rule.obj !== obj || !reaches(e, rule.side)) continue;
    const mult = multiplier(rule.scale, stats, rule.floor0);
    const mean = rule.shielded ? expectedHit(v1, v2, mult, shields, crit) : Math.max(0, (v1 + v2 / 2) * mult * critMean);
    const stack = (num(e.modifiers) & MOD_STACKABLE) !== 0;
    const mode = rule.mode === "heal" ? (turnsOf(e) > 0 ? "ticks" : "instant") : rule.mode;
    if (mode === "instant" || mode === "instant+ticks") part.instant += mean;
    if ((mode === "ticks" || mode === "instant+ticks" || mode === "duration") && turnsOf(e) > 0) {
      part.slots.push({ value: mean, turns: turnsOf(e), stack });
    }
  }
  return part;
}

/** Effets d'un objet que le modèle ne chiffre pas (types inconnus, passifs, usage unique, coût inconnu). */
export function unmodeled(item: ModelItem): { effets: number[]; passifs: number[]; raison: string | null } {
  const effets = (item.effects ?? []).map((e) => num(e.id)).filter((id) => !EFFECT_RULES[id]);
  const passifs = (item.passiveEffects ?? []).map((e) => num(e.id));
  const raison = item.cost == null || item.cost < 0 ? "coût en PT inconnu"
    : item.cooldown === -1 ? "une fois par combat : hors régime" : null;
  return { effets, passifs, raison };
}

/** Un objet que le modèle peut utiliser en régime. */
const usable = (i: ModelItem) => i.cost != null && i.cost >= 0 && i.cooldown !== -1;

type Cand = { cost: number; fixed: number; max: number; val: (k: number) => number };

/** Meilleure combinaison d'usages dans `tp` PT (sac à dos borné) : nombre d'usages par candidat. */
export function knapsack(cands: Cand[], tp: number): number[] {
  const budget = Math.max(0, Math.floor(tp));
  let best = new Float64Array(budget + 1).fill(-Infinity);
  best[0] = 0;
  const picks: Int16Array[] = [];
  const froms: Int16Array[] = [];
  for (const c of cands) {
    const next = Float64Array.from(best);
    const pick = new Int16Array(budget + 1);
    const from = Int16Array.from({ length: budget + 1 }, (_, b) => b);
    for (let b = 0; b <= budget; b++) {
      if (best[b] === -Infinity) continue;
      for (let k = 1; k <= c.max; k++) {
        const to = b + k * c.cost + c.fixed;
        if (to > budget) break;
        const v = best[b] + c.val(k);
        if (v > next[to] + 1e-9) {
          next[to] = v;
          pick[to] = k;
          from[to] = b;
        }
      }
    }
    best = next;
    picks.push(pick);
    froms.push(from);
  }
  let b = 0;
  for (let x = 1; x <= budget; x++) if (best[x] > best[b] + 1e-9) b = x;
  const counts = cands.map(() => 0);
  for (let i = cands.length - 1; i >= 0; i--) {
    counts[i] = picks[i][b];
    b = froms[i][b];
  }
  return counts;
}

const addStats = (base: Stats, buffs: Buff[]) => {
  const s: Stats = { ...base };
  for (const b of buffs) s[b.stat] = num(s[b.stat]) + b.value;
  return s;
};

/**
 * Régime d'un objectif avec une politique de boosts : les objets de `policy` sont lancés dès qu'un de leurs boosts est éteint
 * et qu'ils sont prêts ; les autres objets sont choisis tour par tour. Rend la valeur moyenne par tour et les usages par tour.
 */
function simulate(items: ModelItem[], base: Stats, shields: EnemyShields, obj: Objective, policy: Set<string>) {
  const list = items.filter(usable);
  const cdItems = list.filter((i) => num(i.cooldown) > 0);
  const readyAt = new Map<string, number>(list.map((i) => [i.key, 0]));
  // Effets à durée de l'objectif et boosts actifs : fin (tour exclu) par objet et rang d'effet.
  const slotEnd = new Map<string, number>();
  const buffEnd = new Map<string, { end: number; buff: Buff }>();
  let inHand: string | null = null;
  const seen = new Map<string, number>();
  const credits: number[] = [];
  const usesByTurn: Record<string, number>[] = [];
  const partCache = new Map<string, Part>();
  const part = (i: ModelItem, s: Stats) => {
    const k = `${i.key}|${s.strength}|${s.wisdom}|${s.agility}|${s.resistance}|${s.science}|${s.magic}|${s.life}`;
    let p = partCache.get(k);
    if (!p) partCache.set(k, (p = partOf(i, obj, s, shields)));
    return p;
  };
  for (let t = 0; t < MAX_TURNS; t++) {
    const rem = (m: Map<string, number>) => [...m.entries()].sort().map(([k, end]) => `${k}:${Math.max(0, end - t)}`).join(",");
    const key = [inHand, cdItems.map((i) => Math.max(0, readyAt.get(i.key)! - t)).join(","), rem(slotEnd),
      [...buffEnd.entries()].sort().map(([k, b]) => `${k}:${Math.max(0, b.end - t)}`).join(",")].join("|");
    const s0 = seen.get(key);
    if (s0 != null) {
      const n = t - s0;
      const uses: Record<string, number> = {};
      for (let x = s0; x < t; x++) for (const [k, u] of Object.entries(usesByTurn[x])) uses[k] = (uses[k] ?? 0) + u / n;
      return { perTurn: credits.slice(s0, t).reduce((a, b) => a + b, 0) / n, uses };
    }
    seen.set(key, t);
    let credit = 0;
    const used: Record<string, number> = {};
    const activeBuffs = () => [...buffEnd.values()].filter((b) => b.end > t).map((b) => b.buff);
    let stats = addStats(base, activeBuffs());
    let spent = 0;
    const creditUse = (i: ModelItem, p: Part, k: number) => {
      let v = k * p.instant;
      p.slots.forEach((s, j) => {
        const id = `${i.key}#${j}`;
        if (s.stack) v += k * s.value * s.turns;
        else {
          const end = slotEnd.get(id) ?? 0;
          v += s.value * (t + s.turns - Math.max(end, t));
          slotEnd.set(id, t + s.turns);
        }
      });
      return v;
    };
    // Boosts de la politique d'abord : ils servent aux usages du même tour.
    for (const i of list) {
      if (!policy.has(i.key) || readyAt.get(i.key)! > t) continue;
      const p = part(i, stats);
      if (!p.buffs.length || p.buffs.every((_, j) => (buffEnd.get(`${i.key}#${j}`)?.end ?? 0) > t)) continue;
      const fixed = i.kind === "weapon" && i.key !== inHand ? 1 : 0;
      const tp = num(stats.tp) - spent;
      if (i.cost! + fixed > tp) continue;
      spent += i.cost! + fixed;
      if (i.kind === "weapon") inHand = i.key;
      p.buffs.forEach((b, j) => buffEnd.set(`${i.key}#${j}`, { end: t + b.turns, buff: b }));
      if (num(i.cooldown) > 0) readyAt.set(i.key, t + num(i.cooldown));
      stats = addStats(base, activeBuffs());
      credit += creditUse(i, part(i, stats), 1);
      used[i.key] = (used[i.key] ?? 0) + 1;
    }
    // Autres objets : meilleure combinaison du tour.
    const pool = list.filter((i) => !policy.has(i.key) && readyAt.get(i.key)! <= t);
    const parts = pool.map((i) => part(i, stats));
    const cands: Cand[] = pool.map((i, x) => {
      const p = parts[x];
      const ext = p.slots.reduce((sum, s, j) => {
        if (s.stack) return sum;
        const end = slotEnd.get(`${i.key}#${j}`) ?? 0;
        return sum + s.value * (t + s.turns - Math.max(end, t));
      }, 0);
      const stackPer = p.slots.reduce((sum, s) => sum + (s.stack ? s.value * s.turns : 0), 0);
      const perTurn = num(i.maxUses) > 0 ? num(i.maxUses) : Infinity;
      const max = Math.min(perTurn, num(i.cooldown) > 0 ? 1 : Infinity, i.cost! > 0 ? Infinity : 1, 50);
      return {
        cost: i.cost!, fixed: i.kind === "weapon" && i.key !== inHand ? 1 : 0, max,
        val: (k: number) => k * (p.instant + stackPer) + (k >= 1 ? ext : 0),
      };
    });
    const counts = knapsack(cands, num(stats.tp) - spent);
    let nextHand: string | null = null;
    let handValue = -1;
    pool.forEach((i, x) => {
      const k = counts[x];
      if (!k) return;
      credit += creditUse(i, parts[x], k);
      used[i.key] = (used[i.key] ?? 0) + k;
      if (num(i.cooldown) > 0) readyAt.set(i.key, t + num(i.cooldown));
      // Arme gardée en main pour le tour suivant : la dernière prise, la plus utile si plusieurs.
      if (i.kind === "weapon" && i.key !== inHand && parts[x].instant > handValue) {
        nextHand = i.key;
        handValue = parts[x].instant;
      }
    });
    if (nextHand) inHand = nextHand;
    credits.push(credit);
    usesByTurn.push(used);
  }
  // Pas de cycle trouvé (ne devrait pas arriver) : moyenne des 200 derniers tours.
  const tail = credits.slice(-200);
  return { perTurn: tail.reduce((a, b) => a + b, 0) / tail.length, uses: {} };
}

export type ObjectiveResult = { value: number; uses: Record<string, number> };
export type TurnType = Record<Objective, ObjectiveResult>;

/** Meilleur régime d'un objectif : toutes les politiques de boosts utiles essayées (au plus 32). */
export function bestRegime(items: ModelItem[], stats: Stats, shields: EnemyShields, obj: Objective): ObjectiveResult {
  const buffers = items.filter((i) => usable(i) && partOf(i, obj, stats, shields).buffs.some((b) => BUFF_MATTERS[obj].includes(b.stat)))
    .slice(0, MAX_POLICY_ITEMS);
  let best: ObjectiveResult = { value: -1, uses: {} };
  for (let mask = 0; mask < 1 << buffers.length; mask++) {
    const policy = new Set(buffers.filter((_, j) => mask & (1 << j)).map((i) => i.key));
    const r = simulate(items, stats, shields, obj, policy);
    if (r.perTurn > best.value + 1e-9) best = { value: r.perTurn, uses: r.uses };
  }
  const uses = Object.fromEntries(Object.entries(best.uses).filter(([, u]) => u > 1e-9).map(([k, u]) => [k, Math.round(u * 100) / 100]));
  return { value: round1(Math.max(0, best.value)), uses };
}

/** Tour type d'un équipement : régime de chaque objectif, séparément (on ne les additionne pas : mêmes PT). */
export function turnType(items: ModelItem[], stats: Stats, shields: EnemyShields): TurnType {
  return Object.fromEntries(OBJECTIVES.map((o) => [o, bestRegime(items, stats, shields, o)])) as TurnType;
}

/** Objet du catalogue (`meta/catalog.items`) vu par le modèle. */
export function modelItem(key: string, info: any): ModelItem {
  const n = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : null);
  return {
    key, kind: info?.kind === "weapon" ? "weapon" : "chip", cost: n(info?.cost),
    cooldown: info?.kind === "chip" ? n(info?.cooldown) ?? 0 : 0, maxUses: n(info?.maxUses),
    effects: Array.isArray(info?.effects) ? info.effects : [], passiveEffects: Array.isArray(info?.passiveEffects) ? info.passiveEffects : [],
  };
}
