/**
 * Indicateurs d'un combat, calculés sans Claude à partir de `data.actions` de `fight/get`.
 * Format des actions : `src/model/action.ts` du front officiel ; calcul adapté de `src/component/report/statistics.ts`.
 * Fonctions pures : aucun accès réseau ni Firestore (testées par `test/indicators.test.js`).
 */

/** Version du calcul : à incrémenter quand une règle change, pour savoir quels combats recalculer. */
export const INDICATORS_VERSION = 1;

const A = {
  PLAYER_DEAD: 5, NEW_TURN: 6, LEEK_TURN: 7, END_TURN: 8, MOVE_TO: 10, USE_CHIP: 12, SET_WEAPON: 13,
  USE_WEAPON: 16, PLANT_AWAKE: 17, PLANT_ASLEEP: 18, LIFE_LOST: 101, CARE: 103, BOOST_VITA: 104, RESURRECTION: 105,
  NOVA_DAMAGE: 107, DAMAGE_RETURN: 108, LIFE_DAMAGE: 109, POISON_DAMAGE: 110, AFTEREFFECT: 111, LAMA: 201,
  SHOW_OLD: 202, SAY_OLD: 200, SAY: 203, SHOW: 205, ADD_WEAPON_EFFECT: 301, ADD_CHIP_EFFECT: 302, REMOVE_EFFECT: 303,
  UPDATE_EFFECT: 304, ADD_STACKED_EFFECT: 305,
} as const;
const EFFECT_POISON = 13;

/** Objet du catalogue retrouvé depuis le template d'une action : clé du catalogue (`chip_<item>`) et coût en PT. */
export type ItemRef = { key: string; cost: number | null };
export type CostOf = (kind: "weapon" | "chip", template: number) => ItemRef | null;

/**
 * Index template -> objet, construit depuis `meta/catalog` (`items` et `templates`, écrits par la synchro).
 * Les actions de combat portent le template ; le catalogue est indexé par id d'objet (« item »).
 */
export function costOfCatalog(catalog: { items?: Record<string, any>; templates?: Record<string, Record<string, number>> }): CostOf {
  return (kind, template) => {
    const item = catalog.templates?.[kind]?.[String(template)];
    if (item == null) return null;
    const key = `${kind}_${item}`;
    const cost = catalog.items?.[key]?.cost;
    return { key, cost: typeof cost === "number" ? cost : null };
  };
}

export type LeekIndicators = {
  name: string;
  /** Dégâts infligés aux ennemis (PV retirés), invocations comprises. */
  dmgOut: number;
  /** Dégâts reçus par le poireau lui-même (PV retirés). */
  dmgIn: number;
  healIn: number;
  life: number;
  lifeMax: number;
  deathTurn: number | null;
  turns: number;
  /** PT utilisés par tour : moyenne, PT de base du poireau, nombre de tours sous le total de PT du tour. Null si un coût manque. */
  tpAvg: number | null;
  tpMax: number | null;
  tpUnder: number | null;
  mpAvg: number;
  /** Usages par objet : clé du catalogue (`chip_<item>`, `weapon_<item>`), ou `chip_t<template>` si le catalogue l'ignore. */
  uses: Record<string, number>;
  /**
   * Coups directs (dégâts et dégâts de vie, soumis aux boucliers) donnés par le poireau lui-même à un ennemi, et reçus d'un
   * ennemi ; boucliers absolu et relatif (%) moyens de la cible au moment de nos coups (null sans coup). Un coup entièrement
   * absorbé compte : le moteur émet alors une perte de 0 PV (relevé sur le combat 55193168, 12 coups sous 21 absolu). Absents des combats
   * analysés avant leur ajout (la version du calcul n'a pas changé) : complétés par `withShields` quand `fillIndicators` les lit ;
   * null : détail du combat non rangé, inconnus.
   */
  hitsOut?: number | null;
  hitsIn?: number | null;
  enemyAbsShield?: number | null;
  enemyRelShield?: number | null;
};

/** Indicateurs rangés avant l'ajout des coups et boucliers adverses : un de nos poireaux n'a pas `hitsOut`. */
export const lacksShields = (ind: FightIndicators): boolean =>
  Array.isArray(ind.leeks) && ind.leeks.some((l) => l.hitsOut === undefined);

/**
 * Indicateurs rangés `stored` complétés des seuls coups et boucliers adverses, pris dans `fresh` (recalcul sur le détail
 * rangé ; null : détail non rangé, champs mis à null). Les autres champs restent ceux rangés : la vue utile aux statistiques
 * (`relevantView`) ne change pas, aucun jour n'est à recalculer.
 */
export function withShields(stored: FightIndicators, fresh: FightIndicators | null): FightIndicators {
  return {
    ...stored,
    leeks: stored.leeks.map((l) => {
      if (l.hitsOut !== undefined) return l;
      const f = fresh?.leeks.find((x) => x.name === l.name);
      return {
        ...l, hitsOut: f?.hitsOut ?? null, hitsIn: f?.hitsIn ?? null,
        enemyAbsShield: f?.enemyAbsShield ?? null, enemyRelShield: f?.enemyRelShield ?? null,
      };
    }),
  };
}

const ABS_SHIELDS = new Set([6, 37]);
const REL_SHIELDS = new Set([5, 54]);

export type FightIndicators = {
  version: number;
  turns: number;
  /** Combat arrêté par la limite de tours : aucune équipe entièrement morte. */
  turnLimit: boolean;
  /** PV restants de l'ennemi vivant le plus entamé, en % de ses PV max (boosts de vie compris) ; 0 si tous les ennemis sont morts. */
  enemyLifePct: number | null;
  leeks: LeekIndicators[];
};

type Entity = { id: number; name: string; team: number; summon: boolean; owner: number | null; life: number; lifeMax: number; tp: number | null; alive: boolean };
type Effect = { caster: number; target: number; type: number; value: number; item: number; turns: number };

const round1 = (x: number) => Math.round(x * 10) / 10;

/**
 * Indicateurs de nos poireaux (`names`, invocations exclues) dans un combat terminé.
 *
 * Choix : les dégâts infligés par une invocation (bulbe) sont rattachés à son invocateur ; les dégâts reçus par une
 * invocation ne comptent pas dans ceux du poireau. Les dégâts sont des PV retirés (l'érosion des PV max est exclue).
 * Un poison est attribué au lanceur de l'effet de poison le plus fort sur la cible ; un renvoi, à la dernière cible
 * touchée. Les dégâts entre alliés ne comptent pas comme infligés. Rend null si aucun de nos poireaux n'est dans le combat.
 */
export function indicatorsOf(fight: any, names: string[], costOf: CostOf): FightIndicators | null {
  const data = fight?.data;
  if (!data || !Array.isArray(data.actions) || !Array.isArray(data.leeks)) return null;
  const ents = new Map<number, Entity>();
  for (const l of data.leeks) {
    ents.set(l.id, {
      id: l.id, name: l.name, team: l.team, summon: l.summon === true, owner: l.summon ? (l.owner ?? null) : null,
      life: l.life, lifeMax: l.life, tp: typeof l.tp === "number" ? l.tp : null, alive: true,
    });
  }
  const ours = [...ents.values()].filter((e) => !e.summon && names.includes(e.name));
  if (!ours.length) return null;
  const ourTeam = ours[0].team;
  const ourIds = new Set(ours.map((e) => e.id));

  type Acc = { dmgOut: number; dmgIn: number; healIn: number; deathTurn: number | null; turns: number; tpUsed: number;
    tpUnder: number; mp: number; uses: Record<string, number>; costMissing: boolean; turnTp: number;
    hitsOut: number; hitsIn: number; absAtHits: number; relAtHits: number };
  const acc = new Map<number, Acc>(ours.map((e) => [e.id, {
    dmgOut: 0, dmgIn: 0, healIn: 0, deathTurn: null, turns: 0, tpUsed: 0, tpUnder: 0, mp: 0, uses: {}, costMissing: false, turnTp: 0,
    hitsOut: 0, hitsIn: 0, absAtHits: 0, relAtHits: 0,
  }]));
  const effects = new Map<number, Effect>();
  const weaponOf = new Map<number, number>();
  let current: number | null = null;
  let awakenedFrom: number | null = null;
  let turn = 0;
  let lastHit: number | null = null;

  /** Poireau à nous qui reçoit le crédit d'une action de `source` : lui-même ou son invocateur. */
  const creditOf = (source: number | null): Acc | null => {
    if (source == null) return null;
    const e = ents.get(source);
    const who = e?.summon ? e.owner : source;
    return who != null && ourIds.has(who) ? acc.get(who)! : null;
  };
  const damage = (target: number, value: number, source: number | null) => {
    const t = ents.get(target);
    if (!t) return;
    t.life -= value;
    const hit = acc.get(target);
    if (hit) hit.dmgIn += value;
    const s = source == null ? null : ents.get(source);
    if (s && s.team !== t.team) {
      const c = creditOf(source);
      if (c) c.dmgOut += value;
    }
  };
  const use = (kind: "weapon" | "chip", template: number | undefined) => {
    const a = current == null ? null : acc.get(current);
    if (!a || template == null) return;
    const ref = costOf(kind, template);
    const key = ref?.key ?? `${kind}_t${template}`;
    a.uses[key] = (a.uses[key] ?? 0) + 1;
    if (ref?.cost == null) a.costMissing = true;
    else a.turnTp += ref.cost;
  };
  /** Coup direct de l'entité qui joue sur `target` : boucliers de la cible relevés si c'est nous qui frappons un ennemi. */
  const directHit = (target: number) => {
    const t = ents.get(target);
    const s = current == null ? null : ents.get(current);
    if (!t || !s || s.team === t.team) return;
    const mine = acc.get(s.id);
    if (mine) {
      mine.hitsOut++;
      for (const e of effects.values()) {
        if (e.target !== target) continue;
        if (ABS_SHIELDS.has(e.type)) mine.absAtHits += e.value;
        else if (REL_SHIELDS.has(e.type)) mine.relAtHits += e.value;
      }
    }
    const hit = acc.get(target);
    if (hit) hit.hitsIn++;
  };
  const poisonCaster = (target: number): number | null => {
    let best: Effect | null = null;
    for (const e of effects.values()) if (e.target === target && e.type === EFFECT_POISON && (!best || e.value > best.value)) best = e;
    return best?.caster ?? null;
  };

  for (const a of data.actions as any[]) {
    switch (a[0]) {
      case A.NEW_TURN: turn = a[1]; break;
      case A.LEEK_TURN: {
        current = a[1];
        const c = acc.get(a[1]);
        if (c) { c.turns++; c.turnTp = 0; }
        break;
      }
      case A.END_TURN: {
        const c = acc.get(a[1]);
        if (c) {
          c.tpUsed += c.turnTp;
          if (typeof a[2] === "number" && c.turnTp < a[2]) c.tpUnder++;
        }
        break;
      }
      case A.MOVE_TO: {
        const c = acc.get(a[1]);
        if (c && Array.isArray(a[3])) c.mp += a[3].length;
        break;
      }
      case A.SET_WEAPON: {
        if (current != null) weaponOf.set(current, a[1]);
        const c = current == null ? null : acc.get(current);
        if (c) c.turnTp++;
        break;
      }
      case A.SAY: case A.SAY_OLD: case A.SHOW: case A.SHOW_OLD: case A.LAMA: {
        const c = current == null ? null : acc.get(current);
        if (c) c.turnTp++;
        break;
      }
      case A.USE_WEAPON: lastHit = null; use("weapon", current == null ? undefined : weaponOf.get(current)); break;
      case A.USE_CHIP: lastHit = null; use("chip", a.length === 4 ? a[1] : a[3]); break;
      case A.PLANT_AWAKE:
        if (a[3] !== undefined) { awakenedFrom = current; current = a[1]; }
        break;
      case A.PLANT_ASLEEP:
        if (awakenedFrom != null) { current = awakenedFrom; awakenedFrom = null; }
        break;
      case A.LIFE_LOST: case A.LIFE_DAMAGE: case A.AFTEREFFECT:
        if (a[0] !== A.AFTEREFFECT) directHit(a[1]);
        damage(a[1], a[2], current);
        if (a[1] !== current) lastHit = a[1];
        break;
      case A.DAMAGE_RETURN: damage(a[1], a[2], lastHit); break;
      case A.POISON_DAMAGE: damage(a[1], a[2], poisonCaster(a[1])); break;
      case A.NOVA_DAMAGE: break; // érosion : réduit les PV max, pas les PV
      case A.CARE: {
        const t = ents.get(a[1]);
        if (t) t.life = Math.min(t.lifeMax, t.life + a[2]);
        const c = acc.get(a[1]);
        if (c) c.healIn += a[2];
        break;
      }
      case A.BOOST_VITA: {
        const t = ents.get(a[1]);
        if (t) { t.life += a[2]; t.lifeMax += a[2]; }
        break;
      }
      case A.RESURRECTION: {
        const t = ents.get(a[2]);
        if (t) { t.alive = true; t.life = a[4]; }
        const c = acc.get(a[2]);
        if (c) c.deathTurn = null;
        break;
      }
      case A.PLAYER_DEAD: {
        const t = ents.get(a[1]);
        if (t) { t.alive = false; t.life = 0; }
        const c = acc.get(a[1]);
        if (c) c.deathTurn = turn;
        for (const [id, e] of effects) if (e.target === a[1]) effects.delete(id);
        break;
      }
      case A.ADD_WEAPON_EFFECT: case A.ADD_CHIP_EFFECT:
        effects.set(a[2], { item: a[1], caster: a[3], target: a[4], type: a[5], value: a[6], turns: a[7] });
        break;
      case A.ADD_STACKED_EFFECT: {
        const same = [...effects.values()].find((e) => e.item === a[1] && e.type === a[5] && e.turns === a[7] && e.caster === a[3] && e.target === a[4]);
        if (same) same.value += a[6];
        else effects.set(a[2], { item: a[1], caster: a[3], target: a[4], type: a[5], value: a[6], turns: a[7] });
        break;
      }
      case A.UPDATE_EFFECT: {
        const e = effects.get(a[1]);
        if (e) e.value = a[2];
        break;
      }
      case A.REMOVE_EFFECT: effects.delete(a[1]); break;
    }
  }

  const leeks = [...ents.values()].filter((e) => !e.summon);
  const teams = new Set(leeks.map((e) => e.team));
  const turnLimit = [...teams].every((t) => leeks.some((e) => e.team === t && e.alive));
  const enemies = leeks.filter((e) => e.team !== ourTeam);
  const alive = enemies.filter((e) => e.alive);
  const enemyLifePct = !enemies.length ? null
    : !alive.length ? 0
    : Math.min(...alive.map((e) => Math.round((100 * Math.max(0, e.life)) / Math.max(1, e.lifeMax))));

  return {
    version: INDICATORS_VERSION,
    turns: fight.report?.duration ?? turn,
    turnLimit,
    enemyLifePct,
    leeks: ours.map((e) => {
      const c = acc.get(e.id)!;
      const n = Math.max(1, c.turns);
      return {
        name: e.name, dmgOut: c.dmgOut, dmgIn: c.dmgIn, healIn: c.healIn, life: Math.max(0, e.life), lifeMax: e.lifeMax,
        deathTurn: c.deathTurn, turns: c.turns,
        tpAvg: c.costMissing ? null : round1(c.tpUsed / n), tpMax: e.tp, tpUnder: c.costMissing ? null : c.tpUnder,
        mpAvg: round1(c.mp / n), uses: c.uses,
        hitsOut: c.hitsOut, hitsIn: c.hitsIn,
        enemyAbsShield: c.hitsOut ? round1(c.absAtHits / c.hitsOut) : null,
        enemyRelShield: c.hitsOut ? round1(c.relAtHits / c.hitsOut) : null,
      };
    }),
  };
}

/** Médiane et moyenne d'une série, avec son échantillon. */
export type Stat = { n: number; median: number | null; mean: number | null };

function stat(values: (number | null | undefined)[]): Stat {
  const v = values.filter((x): x is number => typeof x === "number" && Number.isFinite(x)).sort((a, b) => a - b);
  if (!v.length) return { n: 0, median: null, mean: null };
  const mid = Math.floor(v.length / 2);
  const median = v.length % 2 ? v[mid] : (v[mid - 1] + v[mid]) / 2;
  return { n: v.length, median: round1(median), mean: round1(v.reduce((s, x) => s + x, 0) / v.length) };
}

/** Indicateurs agrégés, avec leur clé dans l'objet rendu. */
const METRICS: Record<string, (l: LeekIndicators, f: FightIndicators) => number | null> = {
  dmgOut: (l) => l.dmgOut,
  dmgIn: (l) => l.dmgIn,
  healIn: (l) => l.healIn,
  lifeEndPct: (l) => Math.round((100 * l.life) / Math.max(1, l.lifeMax)),
  deathTurn: (l) => l.deathTurn,
  enemyLifePct: (_, f) => f.enemyLifePct,
  turns: (_, f) => f.turns,
  tpAvg: (l) => l.tpAvg,
  tpUnderPct: (l) => (l.tpUnder == null || !l.turns ? null : Math.round((100 * l.tpUnder) / l.turns)),
  mpAvg: (l) => l.mpAvg,
};

/**
 * Agrégat des combats d'un poireau : compte par résultat, puis médiane et moyenne de chaque indicateur, séparément
 * pour les victoires et les défaites. Chaque indicateur porte son échantillon (`n`) ; `noDetail` compte les combats
 * sans indicateurs ; `unknown` les combats au résultat inconnu (camp non identifié), hors victoires, nuls et défaites
 * (même règle que `fightSet.tally`), mais comptés dans `total`.
 */
export function aggregate(fights: { result: string | null; indicators?: FightIndicators | null }[], name: string) {
  const count = { total: fights.length, win: 0, draw: 0, loss: 0, unknown: 0, noDetail: 0, turnLimit: 0 };
  const rows: Record<"win" | "draw" | "loss", { l: LeekIndicators; f: FightIndicators }[]> = { win: [], draw: [], loss: [] };
  for (const f of fights) {
    if (f.result === "win") count.win++;
    else if (f.result === "loss") count.loss++;
    else if (f.result === "draw") count.draw++;
    else count.unknown++;
    const l = f.indicators?.leeks?.find((x) => x.name === name);
    if (!f.indicators || !l) { count.noDetail++; continue; }
    if (f.indicators.turnLimit) count.turnLimit++;
    if (f.result === "win" || f.result === "draw" || f.result === "loss") rows[f.result].push({ l, f: f.indicators });
  }
  const side = (r: { l: LeekIndicators; f: FightIndicators }[]) => ({
    n: r.length,
    metrics: Object.fromEntries(Object.entries(METRICS).map(([k, get]) => [k, stat(r.map(({ l, f }) => get(l, f)))])),
  });
  return { ...count, wins: side(rows.win), draws: side(rows.draw), losses: side(rows.loss) };
}
