/**
 * Vérifications mécaniques de la revue des combats (J12), sans appel à Claude : le journal de l'IA (`fight/get-logs`) découpé
 * en tours, lu ligne par ligne, et le détail du combat (`fight/get`) rejoué pour les PV et les positions. Fonctions pures,
 * testées sur des extraits réels (`test/reviewChecks.test.js`). Formats des lignes : ceux du dépôt Leekwars-AIs
 * (`BookJournal.ts`, `BookPlanner.ts`, `StagnationTracker.ts`, `TurnObservation.ts`) ; une ligne d'une autre forme est
 * ignorée, jamais devinée. Ce que HQ ne sait pas calculer (cases atteignables avec et sans alliés : HQ n'a pas de calcul de
 * chemin) n'est pas produit.
 */

/** Journal brut de `fight/get-logs` : `{fermier: {action: [[entité, type, texte], …]}}`. */
export type RawLogs = Record<string, Record<string, [number, number, string][]>>;

/** Ligne `[History] T<n> TP u/d MP u/d dealt x taken y` : bilan d'un tour (`taken` : PV perdus depuis la fin du tour d'avant, nets des soins). */
export type History = { turn: number; tpUsed: number; tp: number; mpUsed: number; mp: number; dealt: number; taken: number };

/** Un tour d'un module (poireau et ses bulbes, qui jouent dans son module) : lignes du poireau et lignes de ses bulbes. */
export type LogTurn = {
  module: string;
  /** Tour fermé par la ligne `[History]` ; null : lignes après la dernière (tour interrompu, fin du combat). */
  turn: number | null;
  /** Lignes écrites avant le début du tour du poireau : tours de ses bulbes à la manche précédente. */
  bulb: string[];
  own: string[];
  history: History | null;
};

const HISTORY_RE = /^\[History\] T(\d+) TP (\d+)\/(\d+) MP (\d+)\/(\d+) dealt (-?\d+(?:\.\d+)?) taken (-?\d+(?:\.\d+)?)/;
/** Début du tour du poireau : marqueur de tour, puis observation (aucune au tour d'un bulbe). */
const START_RE = /^(=== .*TURN START ===|\[Reachable\]|\[Threat\]|\[Observe\])/;
/**
 * Longueur gardée d'une ligne du journal (caractères) : les plus longues lignes réelles font environ 400 caractères. Une ligne
 * hostile ou corrompue (100 000 chiffres) est coupée avant toute expression régulière, qui reste ainsi bornée en temps.
 */
export const MAX_LOG_LINE = 4_000;

export function parseHistory(text: string): History | null {
  const m = HISTORY_RE.exec(text);
  if (!m) return null;
  const n = (i: number) => Number(m[i]);
  return { turn: n(1), tpUsed: n(2), tp: n(3), mpUsed: n(4), mp: n(5), dealt: n(6), taken: n(7) };
}

/**
 * Journal découpé en tours, module par module (fermier et entité qui écrit), dans l'ordre des actions : une ligne `[History]`
 * ferme un tour. Les lignes d'un tour écrites avant le début de celui du poireau (`START_RE`) sont celles de ses bulbes.
 */
export function logTurns(raw: RawLogs | null | undefined): LogTurn[] {
  const byModule = new Map<string, string[]>();
  for (const [farmer, actions] of Object.entries(raw ?? {})) {
    for (const a of Object.keys(actions ?? {}).map(Number).sort((x, y) => x - y)) {
      for (const entry of actions[String(a)] ?? []) {
        const text = String(entry?.[2] ?? "").slice(0, MAX_LOG_LINE).trim();
        if (!text) continue;
        const key = `${farmer}:${entry?.[0]}`;
        if (!byModule.has(key)) byModule.set(key, []);
        byModule.get(key)!.push(text);
      }
    }
  }
  const out: LogTurn[] = [];
  for (const [module, lines] of byModule) {
    let cur: string[] = [];
    let last = 0;
    const close = (history: History | null) => {
      const start = cur.findIndex((l) => START_RE.test(l));
      const cut = start < 0 ? 0 : start;
      out.push({ module, turn: history?.turn ?? (cur.length ? last + 1 : null), bulb: cur.slice(0, cut), own: cur.slice(cut), history });
      cur = [];
    };
    for (const l of lines) {
      cur.push(l);
      const h = l.startsWith("[History]") ? parseHistory(l) : null;
      if (h) {
        close(h);
        last = h.turn;
      }
    }
    if (cur.length) close(null);
  }
  return out;
}

// ---- Lecture des lignes du livre ----

const NUM = "(-?\\d+(?:\\.\\d+)?)";
/** Premier crochet d'un texte : l'étape du tour 1 (`[<case de tir>><case finale> <combo> … s <score>…]`). */
const firstStep = (text: string): string | null => {
  const i = text.indexOf("[");
  const j = i < 0 ? -1 : text.indexOf("]", i);
  return j < 0 ? null : text.slice(i, j + 1);
};
const num = (re: RegExp, text: string): number | null => {
  const m = re.exec(text);
  return m ? Number(m[1]) : null;
};
const stepScore = (step: string) => num(new RegExp(` s ${NUM}`), step);
const stepDamage = (step: string) => num(new RegExp(` dmg ${NUM}`), step);
const stepLethal = (step: string) => num(new RegExp(` lethal ${NUM}`), step);

/** Ce qu'un tour du poireau dit de sa décision. */
export type TurnFacts = {
  module: string;
  turn: number | null;
  history: History | null;
  /** Lignes `[Book] beam <total>: [tour 1] …` : total d'enchaînement et étape du tour 1. */
  beams: { total: number; step: string }[];
  chosen: string | null;
  unchosen: { step: string; reason: string } | "none" | null;
  danger: { cell: number; danger: number; exposed: number; loss: number } | null;
  forecast: { turn: number; cell: number; predicted: number; actual: number | null; error: number | null; kills: string } | null;
  threat: { cells: number; candidates: number } | null;
  reachable: number | null;
};

export function turnFacts(t: LogTurn): TurnFacts {
  const f: TurnFacts = {
    module: t.module, turn: t.turn, history: t.history, beams: [], chosen: null, unchosen: null, danger: null, forecast: null, threat: null,
    reachable: null,
  };
  for (const l of t.own) {
    let m: RegExpExecArray | null;
    if ((m = new RegExp(`^\\[Book\\] beam ${NUM}: `).exec(l))) {
      const step = firstStep(l.slice(m[0].length));
      if (step) f.beams.push({ total: Number(m[1]), step });
    } else if (l.startsWith("[Book] chosen")) {
      // Le premier `chosen` du tour du poireau est le sien (ses bulbes jouent après lui, dans le tour suivant du journal).
      f.chosen ??= firstStep(l.slice(l.indexOf(":")));
    } else if (l.startsWith("[Book] unchosen with more damage: ")) {
      const rest = l.slice("[Book] unchosen with more damage: ".length);
      if (rest.startsWith("none")) f.unchosen = "none";
      else {
        const step = firstStep(rest);
        const r = rest.indexOf(" reason: ");
        if (step) f.unchosen = { step, reason: r < 0 ? "" : rest.slice(r + 9) };
      }
    } else if ((m = new RegExp(`^\\[Book\\] danger by enemy at (\\d+): .*; danger ${NUM}, exposed ${NUM}, loss ${NUM}`).exec(l))) {
      f.danger = { cell: Number(m[1]), danger: Number(m[2]), exposed: Number(m[3]), loss: Number(m[4]) };
    } else if ((m = new RegExp(`^\\[Book\\] turn-2 forecast of turn (\\d+) at cell (\\d+): predicted ${NUM}, (?:actual ${NUM}, error \\+?${NUM}|actual unknown)`).exec(l))) {
      const kills = /enemies the chain kills by then: ([^)]*)\)/.exec(l)?.[1] ?? "?";
      f.forecast = {
        turn: Number(m[1]), cell: Number(m[2]), predicted: Number(m[3]), actual: m[4] == null ? null : Number(m[4]),
        error: m[5] == null ? null : Number(m[5]), kills,
      };
    } else if ((m = /^\[Threat\] (\d+)\/(\d+) cells/.exec(l))) {
      f.threat = { cells: Number(m[1]), candidates: Number(m[2]) };
    } else if ((m = /^\[Reachable\] me:(\d+)/.exec(l))) {
      f.reachable = Number(m[1]);
    }
  }
  return f;
}

/** Tours du poireau lus dans le journal (tours de ses bulbes exclus), dans l'ordre. */
export const leekTurns = (raw: RawLogs | null | undefined): TurnFacts[] => logTurns(raw).map(turnFacts);

// ---- (a) Plan écarté : est-il dans le faisceau, et que vaut son total ? ----

export type UnchosenCheck = {
  tour: number | null;
  plan: string;
  /** Motif écrit par l'IA (avant la fiche 329 du dépôt Leekwars-AIs, il décrit le plan écarté, pas ce qui a décidé). */
  motifJournal: string;
  letal: boolean;
  chanceDeMort: number | null;
  scoreEtapeEcarte: number | null;
  scoreEtapeRetenu: number | null;
  /** Meilleur total d'enchaînement des lignes `beam` dont le tour 1 est le plan écarté ; null : aucune. */
  totalEcarte: number | null;
  totalRetenu: number | null;
  verdict: string;
};

/**
 * Le meilleur plan écarté qui infligeait plus (`unchosen with more damage`) face au faisceau du même tour : le choix se fait
 * sur le total d'enchaînement (`[Book] beam <total>`), pas sur le score d'étape `s`. Totaux lus sur les lignes `beam` dont
 * le tour 1 est exactement l'étape écrite ; à défaut, ceux que le motif lui-même donne (`chain total a < b`,
 * `not kept in the beam (… chain total c)`).
 */
export function unchosenCheck(f: TurnFacts): UnchosenCheck | null {
  if (f.unchosen === null || f.unchosen === "none") return null;
  const { step, reason } = f.unchosen;
  const best = (s: string | null) => {
    let v: number | null = null;
    for (const b of f.beams) if (b.step === s && (v === null || b.total > v)) v = b.total;
    return v;
  };
  let totalEcarte = best(step);
  let totalRetenu = best(f.chosen);
  const said = new RegExp(`chain total ${NUM} (?:<|vs) ${NUM}`).exec(reason);
  if (said) {
    totalEcarte ??= Number(said[1]);
    totalRetenu ??= Number(said[2]);
  }
  const notKept = /not kept in the beam/.test(reason);
  const kept = new RegExp(`chain total ${NUM}\\)`).exec(reason);
  if (notKept && kept) totalRetenu ??= Number(kept[1]);
  const lethal = /(^|; )lethal/.test(reason) || stepLethal(step) !== null;
  let verdict: string;
  if (totalEcarte !== null && totalRetenu !== null) {
    verdict = totalEcarte < totalRetenu
      ? "plan présent dans le faisceau, total inférieur au retenu"
      : "plan présent dans le faisceau, total au moins égal au retenu (le rang du tour joué ou un contrôle a décidé : à expliquer)";
  } else if (notKept) {
    verdict = "plan absent du faisceau (aucune suite gardée ne l'ouvre)";
  } else if (!f.beams.length) {
    verdict = "aucune ligne beam dans le journal de ce tour : total inconnu";
  } else {
    verdict = totalRetenu === null ? "plan et retenu absents des lignes beam : totaux inconnus" : "plan absent des lignes beam du tour (hors des suites gardées)";
  }
  return {
    tour: f.turn, plan: step, motifJournal: reason.slice(0, 200), letal: lethal, chanceDeMort: stepLethal(step),
    scoreEtapeEcarte: stepScore(step), scoreEtapeRetenu: f.chosen ? stepScore(f.chosen) : null, totalEcarte, totalRetenu, verdict,
  };
}

// ---- (b) Danger prévu de la case finale face aux dégâts subis ----

export type DangerRow = {
  tour: number;
  case: number;
  danger: number;
  pertePrevue: number;
  /** `taken` de la ligne `[History]` du tour suivant : PV perdus entre la fin de ce tour et le début du suivant, nets des soins. */
  subiEnsuite: number | null;
  ptUtilises: number | null;
};

/** Par tour du poireau : danger et perte prévus sur la case finale retenue (`danger by enemy at`), puis ce qui a été subi. */
export function dangerRows(turns: TurnFacts[]): DangerRow[] {
  const byTurn = new Map<string, TurnFacts>();
  for (const t of turns) if (t.turn !== null) byTurn.set(`${t.module}:${t.turn}`, t);
  const rows: DangerRow[] = [];
  for (const t of turns) {
    if (t.turn === null || !t.danger) continue;
    const next = byTurn.get(`${t.module}:${t.turn + 1}`)?.history ?? null;
    rows.push({
      tour: t.turn, case: t.danger.cell, danger: t.danger.danger, pertePrevue: t.danger.loss, subiEnsuite: next ? next.taken : null,
      ptUtilises: t.history?.tpUsed ?? null,
    });
  }
  return rows;
}

/** Perte subie nettement au-delà de la perte prévue : plus de 50 PV et plus du double. */
export const underForecast = (r: DangerRow) => r.subiEnsuite !== null && r.subiEnsuite - r.pertePrevue > Math.max(50, r.pertePrevue);

// ---- (c) Motifs comptés, par combat puis par version ----

export type PatternCounts = {
  combats: number;
  tours: number;
  tours0PT: number;
  ecartes: number;
  ecartesLetaux: number;
  /** Écarté mortel au score d'étape meilleur que celui du retenu : le cas où le motif `lethal` du journal trompe. */
  ecartesLetauxScoreEtapeMeilleur: number;
  ecartesPresentsTotalInferieur: number;
  ecartesHorsFaisceau: number;
  dangerNulSubiNul: number;
  perteSousEstimee: number;
};

export const emptyCounts = (): PatternCounts => ({
  combats: 0, tours: 0, tours0PT: 0, ecartes: 0, ecartesLetaux: 0, ecartesLetauxScoreEtapeMeilleur: 0, ecartesPresentsTotalInferieur: 0,
  ecartesHorsFaisceau: 0, dangerNulSubiNul: 0, perteSousEstimee: 0,
});

export function patternCounts(turns: TurnFacts[], into: PatternCounts = emptyCounts()): PatternCounts {
  into.combats++;
  for (const t of turns) {
    if (!t.history) continue;
    into.tours++;
    if (t.history.tpUsed === 0) into.tours0PT++;
    const c = unchosenCheck(t);
    if (c) {
      into.ecartes++;
      if (c.letal) {
        into.ecartesLetaux++;
        if (c.scoreEtapeEcarte !== null && c.scoreEtapeRetenu !== null && c.scoreEtapeEcarte > c.scoreEtapeRetenu) into.ecartesLetauxScoreEtapeMeilleur++;
      }
      if (c.verdict.startsWith("plan présent dans le faisceau, total inférieur")) into.ecartesPresentsTotalInferieur++;
      else if (c.verdict.startsWith("plan absent")) into.ecartesHorsFaisceau++;
    }
  }
  for (const r of dangerRows(turns)) {
    if (r.danger === 0 && r.subiEnsuite === 0) into.dangerNulSubiNul++;
    if (underForecast(r)) into.perteSousEstimee++;
  }
  return into;
}

const r1 = (v: number) => (Math.round(v * 10) / 10).toString();
const raw1 = (step: string) => step.slice(0, 600).replace(/(?<![\d.])-?\d{1,20}\.\d{4,30}/g, (x) => Number(x).toFixed(1));

/** Une ligne par plan écarté : tour, plan, chance de mort, verdict, totaux et scores d'étape. */
export function unchosenText(c: UnchosenCheck): string {
  const totals = c.totalEcarte !== null || c.totalRetenu !== null ? ` (total écarté ${c.totalEcarte ?? "?"}, retenu ${c.totalRetenu ?? "?"})` : "";
  return `T${c.tour ?? "?"} écarté ${raw1(c.plan).slice(0, 180)}${c.chanceDeMort !== null ? ` mort ${c.chanceDeMort}` : ""} : ${c.verdict}${totals} ; ` +
    `score d'étape écarté ${c.scoreEtapeEcarte ?? "?"}, retenu ${c.scoreEtapeRetenu ?? "?"}`;
}

/** Vérifications d'un combat lu, prêtes pour Claude (données calculées par HQ, sans Claude), une ligne par constat. */
export function fightChecks(raw: RawLogs | null | undefined) {
  const turns = leekTurns(raw);
  const rows = dangerRows(turns);
  const forecasts = turns.flatMap((t) => (t.forecast && t.forecast.error !== null ? [t.forecast] : []));
  const comparable = forecasts.filter((f) => f.kills === "none");
  const meanAbs = comparable.length ? comparable.reduce((s, f) => s + Math.abs(f.error!), 0) / comparable.length : null;
  const checks = turns.flatMap((t) => unchosenCheck(t) ?? []);
  return {
    ecartes: checks.map(unchosenText),
    dangerParTour: rows.map((r) =>
      `T${r.tour} c${r.case} danger ${r1(r.danger)} perte prévue ${r1(r.pertePrevue)} -> subi ${r.subiEnsuite ?? "?"}` +
      `${underForecast(r) ? " (au-delà)" : ""}${r.ptUtilises === 0 ? " (0 PT)" : ""}`),
    previsionTour2: {
      lignes: forecasts.length, comparables: comparable.length,
      erreurAbsolueMoyenne: meanAbs === null ? null : Math.round(meanAbs * 10) / 10,
      pires: [...comparable].sort((a, b) => Math.abs(b.error!) - Math.abs(a.error!)).slice(0, 3)
        .map((f) => `tour ${f.turn} case ${f.cell} : prévu ${f.predicted}, réel ${f.actual}, erreur ${f.error}`),
    },
    motifs: patternCounts(turns),
  };
}

// ---- PV et positions par tour, rejoués depuis `fight/get` ----

const A = {
  START: 0, PLAYER_DEAD: 5, NEW_TURN: 6, LEEK_TURN: 7, SUMMON: 9, MOVE_TO: 10, USE_CHIP: 12, LIFE_LOST: 101, CARE: 103, BOOST_VITA: 104,
  RESURRECTION: 105, DAMAGE_RETURN: 108, LIFE_DAMAGE: 109, POISON_DAMAGE: 110, AFTEREFFECT: 111,
} as const;
/** Effets du jeu qui déplacent le lanceur (téléportation) ou l'échangent avec la cible (permutation). */
const EFFECT_TELEPORT = 10;
const EFFECT_PERMUTATION = 11;

export type MoveChips = { teleport: Set<number>; swap: Set<number> };

/** Templates des puces qui déplacent, lus dans le catalogue (`meta/catalog` : `templates.chip` et effets de `items`). */
export function moveChipsOf(catalog: { items?: Record<string, any>; templates?: Record<string, Record<string, number>> }): MoveChips {
  const out: MoveChips = { teleport: new Set(), swap: new Set() };
  for (const [template, item] of Object.entries(catalog.templates?.chip ?? {})) {
    const ids = ((catalog.items?.[`chip_${item}`]?.effects ?? []) as any[]).map((e) => e?.id);
    if (ids.includes(EFFECT_TELEPORT)) out.teleport.add(Number(template));
    if (ids.includes(EFFECT_PERMUTATION)) out.swap.add(Number(template));
  }
  return out;
}

/**
 * PV et case de chaque entité présente au début de chaque tour du poireau `leekName` (`T12 : Kassbi 11/1391 c503 ; …`), puis
 * l'état final. Rejoue les actions de `fight/get` : invocations, déplacements, puces de `moves`, pertes, soins, morts. `turns` :
 * tours à garder (tous si absent). Le camp du poireau est marqué `nous`.
 */
export function fightStates(fight: any, leekName: string, moves: MoveChips, turns?: Set<number>): string[] {
  const data = fight?.data;
  if (!data || !Array.isArray(data.actions) || !Array.isArray(data.leeks)) return [];
  type E = { id: number; name: string; team: number; life: number; max: number; cell: number | null; present: boolean; alive: boolean };
  const ents = new Map<number, E>();
  for (const l of data.leeks) {
    ents.set(l.id, {
      id: l.id, name: String(l.name), team: l.team, life: l.life, max: l.life, cell: l.cellPos ?? null, present: l.summon !== true, alive: true,
    });
  }
  const me = [...ents.values()].find((e) => e.name === leekName && e.present);
  if (!me) return [];
  const label = (e: E) => `${e.team === me.team ? "nous" : "eux"} ${e.name}${data.leeks.some((x: any) => x.id !== e.id && x.name === e.name) ? `#${e.id}` : ""}`;
  const snapshot = (head: string) =>
    `${head} : ${[...ents.values()].filter((e) => e.present && e.alive).map((e) => `${label(e)} ${Math.max(0, Math.round(e.life))}/${e.max} c${e.cell ?? "?"}`).join(" ; ")}`;
  const out: string[] = [];
  let turn = 1;
  let current: number | null = null;
  const hurt = (id: number, v: number) => {
    const e = ents.get(id);
    if (e) e.life -= v;
  };
  for (const a of data.actions as any[]) {
    switch (a[0]) {
      case A.NEW_TURN: turn = a[1]; break;
      case A.LEEK_TURN:
        current = a[1];
        if (a[1] === me.id && (!turns || turns.has(turn))) out.push(snapshot(`T${turn}`));
        break;
      case A.SUMMON: {
        const e = ents.get(a[2]);
        if (e && a[4] !== 0) { e.present = true; e.alive = true; e.cell = a[3]; }
        break;
      }
      case A.MOVE_TO: {
        const e = ents.get(a[1]);
        if (e) e.cell = a[2];
        break;
      }
      case A.USE_CHIP: {
        // Forme à 4 éléments : [12, template, case, résultat] ; un lancer raté ne déplace pas.
        const e = current == null ? undefined : ents.get(current);
        if (!e || a.length !== 4 || !(a[3] > 0)) break;
        if (moves.teleport.has(a[1])) e.cell = a[2];
        else if (moves.swap.has(a[1])) {
          const other = [...ents.values()].find((x) => x.present && x.alive && x.cell === a[2]);
          if (other) { other.cell = e.cell; e.cell = a[2]; }
        }
        break;
      }
      case A.LIFE_LOST: case A.LIFE_DAMAGE: case A.AFTEREFFECT: case A.DAMAGE_RETURN: case A.POISON_DAMAGE: hurt(a[1], a[2]); break;
      case A.CARE: {
        const e = ents.get(a[1]);
        if (e) e.life = Math.min(e.max, e.life + a[2]);
        break;
      }
      case A.BOOST_VITA: {
        const e = ents.get(a[1]);
        if (e) { e.life += a[2]; e.max += a[2]; }
        break;
      }
      case A.RESURRECTION: {
        const e = ents.get(a[2]);
        if (e) { e.alive = true; e.life = a[4]; }
        break;
      }
      case A.PLAYER_DEAD: {
        const e = ents.get(a[1]);
        if (e) {
          e.alive = false;
          e.life = 0;
          out.push(`mort au tour ${turn} : ${label(e)}`);
        }
        break;
      }
    }
  }
  out.push(snapshot("fin"));
  return out;
}
