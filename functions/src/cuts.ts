/**
 * Deux sortes de « coupure » dans un combat, à ne pas confondre :
 * - recherche écourtée (`ecourtee`) : l'IA arrête elle-même la recherche de son plan pour tenir son budget d'opérations
 *   (ligne `COUPURE [livre]`, `COUPURE [repli]`…) ; elle joue le meilleur plan trouvé. Comportement normal.
 * - coupure du jeu (`jeu`) : le jeu a coupé l'IA (trop d'opérations, tour perdu) et rechargé son module ; ligne
 *   `COUPURE [jeu] : … module rechargé au tour N`, `[Guard] context reloaded at turn N`, erreur 101 du journal ou action
 *   AI_ERROR (1002) du combat.
 * Source unique de la règle côté serveur ; cas dans `test/fixtures/cut-classification.json`. L'app ne reclasse pas les
 * lignes : elle lit les champs `searchCuts` et `gameCuts` du rapport (`fightReport.ts`).
 */

export type CutKind = "ecourtee" | "jeu";

/** Action du combat (`data.actions`) : erreur de l'IA d'une entité, `[1002, entité, …]`. */
export const ACTION_AI_ERROR = 1002;

const GAME_CUT = /^COUPURE \[jeu\]/;
const GUARD_RELOAD = /^\[Guard\] context reloaded at turn (\d+)/;
const SEARCH_CUT = /^COUPURE \[([^\]]*)\]/;
const RELOAD_TURN = /module rechargé au tour (\d+)/;

/** Sorte de coupure d'une ligne du journal de notre IA, ou null pour une ligne ordinaire. */
export function classifyCut(line: unknown): CutKind | null {
  const t = String(line ?? "").trim();
  if (GAME_CUT.test(t) || GUARD_RELOAD.test(t)) return "jeu";
  return SEARCH_CUT.test(t) ? "ecourtee" : null;
}

/** Origine d'une recherche écourtée (`livre`, `repli`, `carte de danger`…), ou null. */
export function cutOrigin(line: unknown): string | null {
  return SEARCH_CUT.exec(String(line ?? "").trim())?.[1] ?? null;
}

/** Tour annoncé par une ligne de rechargement du module (`… au tour N`, `… at turn N`), ou null. */
export function reloadTurn(line: unknown): number | null {
  const t = String(line ?? "").trim();
  const m = RELOAD_TURN.exec(t) ?? GUARD_RELOAD.exec(t);
  return m ? Number(m[1]) : null;
}

/**
 * Indice d'une coupure du jeu : `direct` (action AI_ERROR ou erreur 101, au tour coupé) ou `reload` (ligne de
 * rechargement du module, écrite au tour où l'IA reprend). `owner` : poireau qui exécute l'IA (l'invocateur d'un bulbe).
 */
export type GameCutSignal = { kind: "direct" | "reload"; source: string; entity: number; owner: number; turn: number; text?: string };
/** `text` : texte du premier indice qui en porte un (ligne du journal), ou chaîne vide. */
export type GameCut = { entity: number; owner: number; turn: number; sources: string[]; text: string };

/**
 * Une coupure du jeu par tour perdu, quel que soit le nombre d'indices qui la signalent. Les indices directs d'un même
 * tour et d'un même poireau (ou de ses bulbes) n'en font qu'une. Une ligne de rechargement au tour N se rattache à la
 * plus ancienne coupure directe du même poireau, au tour N ou avant, qui n'a pas encore la sienne ; sinon elle compte
 * seule (tour perdu sans action AI_ERROR dans le combat). Rendues dans l'ordre des tours.
 */
export function mergeGameCuts(signals: GameCutSignal[]): GameCut[] {
  const cuts: (GameCut & { reloaded: boolean })[] = [];
  const add = (c: GameCut, s: string, text = "") => {
    if (!c.sources.includes(s)) c.sources.push(s);
    c.text ||= text;
  };
  const byTurn = (a: { turn: number }, b: { turn: number }) => a.turn - b.turn;
  const rank = (s: GameCutSignal) => (s.source === "AI_ERROR" ? 0 : 1);
  // AI_ERROR d'abord : il porte l'entité exacte (bulbe ou poireau) ; l'erreur 101 du journal s'y rattache.
  const direct = signals.filter((s) => s.kind === "direct").sort((a, b) => byTurn(a, b) || rank(a) - rank(b));
  for (const s of direct) {
    const same = cuts.find((c) => c.owner === s.owner && c.turn === s.turn && (c.entity === s.entity || s.source !== "AI_ERROR"));
    if (same) add(same, s.source, s.text);
    else cuts.push({ entity: s.entity, owner: s.owner, turn: s.turn, sources: [s.source], text: s.text ?? "", reloaded: false });
  }
  // Les lignes `COUPURE [jeu]` et `[Guard]` d'un même rechargement (même poireau, même tour) n'en font qu'un.
  const reloads = new Map<string, GameCut>();
  for (const s of signals.filter((x) => x.kind === "reload")) {
    const key = `${s.owner}:${s.turn}`;
    const r = reloads.get(key);
    if (r) add(r, s.source, s.text);
    else reloads.set(key, { entity: s.entity, owner: s.owner, turn: s.turn, sources: [s.source], text: s.text ?? "" });
  }
  for (const r of [...reloads.values()].sort(byTurn)) {
    // Les coupures déjà rangées sont directes (triées par tour) ; celles nées d'un rechargement sont marquées `reloaded`.
    const first = cuts.find((c) => c.owner === r.owner && !c.reloaded && c.turn <= r.turn);
    if (first) {
      first.reloaded = true;
      r.sources.forEach((s) => add(first, s, r.text));
    } else cuts.push({ ...r, reloaded: true });
  }
  return cuts.sort((a, b) => a.turn - b.turn || a.entity - b.entity).map(({ reloaded: _, ...c }) => c);
}

/** Événement d'un rapport, tel que rangé dans Firestore (nouveau ou ancien format). */
type StoredEvent = { who?: unknown; count?: unknown };

/** Le poireau `leek` ou l'un de ses bulbes ; tous nos poireaux si `leek` est absent. */
export const isOf = (who: unknown, leek?: string | null) =>
  leek == null || String(who ?? "") === leek || String(who ?? "").endsWith(`(bulbe de ${leek})`);

/**
 * Comptes de coupures d'un rapport rangé, pour un poireau et ses bulbes (ou tous). Un rapport d'avant la distinction
 * (champs `cuts` et `interruptions` seulement) rend son ancien total dans `nonDistinguees`. Null sans rapport. Même
 * règle que `coupuresDe` (app, `lib/features/stats/stats.dart`) ; cas partagés dans `test/fixtures/stats-questions.json`.
 */
export function cutCounts(report: any, leek?: string | null) {
  if (!report || typeof report !== "object") return null;
  const list = (k: string): StoredEvent[] => (Array.isArray(report[k]) ? report[k] : []);
  const count = (e: StoredEvent) => (typeof e?.count === "number" && Number.isFinite(e.count) ? e.count : 1);
  if (Array.isArray(report.gameCuts)) {
    return {
      ecourtees: list("searchCuts").filter((e) => isOf(e?.who, leek)).reduce((a, e) => a + count(e), 0),
      jeu: list("gameCuts").filter((e) => isOf(e?.who, leek)).length,
      nonDistinguees: 0,
    };
  }
  const old = [...list("cuts"), ...list("interruptions")].filter((e) => isOf(e?.who, leek));
  return { ecourtees: 0, jeu: 0, nonDistinguees: old.reduce((a, e) => a + count(e), 0) };
}
