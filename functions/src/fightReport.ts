import { ACTION_AI_ERROR, classifyCut, cutOrigin, GameCutSignal, mergeGameCuts, reloadTurn } from "./cuts";

/**
 * Rapport détaillé d'un combat (page « Analyse du combat ») : tour par tour de nos poireaux et de leurs bulbes, recherches
 * écourtées et coupures du jeu (règle dans `cuts.ts`), erreurs de l'IA. Lu dans le détail du combat (`fight/get`, public) et dans le journal de l'IA (`fight/get-logs`, session
 * du compte du combat). Fonctions pures testées par `test/fightReport.test.js` ; la fonction serveur est dans `analysis.ts`.
 * Le rapport complet est rangé à part, dans `fightReports/{id}` ; le combat ne porte que son résumé (`reportSummary`), lu
 * par les cartes des statistiques et les contextes de Claude : un écran qui écoute tous les combats ne reçoit pas le détail.
 */

/** Version du rapport : à incrémenter quand une règle change, pour que les combats déjà rapportés soient recalculés. */
export const REPORT_VERSION = 4;

/** Journal brut de `fight/get-logs` : `{fermier: {action: [[entité, type, texte, code?, paramètres?], …]}}`. */
export type RawLogEntry = [number, number, string?, number?, unknown[]?];
export type RawFightLogs = Record<string, Record<string, RawLogEntry[]>>;

export type TurnLine = {
  turn: number;
  tpUsed: number;
  tpMax: number;
  mpUsed: number;
  mpMax: number;
  dealt: number;
  taken: number;
  /** Actions du tour telles que l'IA les écrit (`move:5:-; protein:1:-`), coupées à 200 caractères. */
  actions: string;
};

export type ReportEntity = { entity: number; name: string; summonOf: string | null; turns: TurnLine[] };
/** Événement regroupé par auteur et texte : tours où il s'est produit (sans doublon, 64 au plus) et nombre total. */
export type ReportEvent = { turns: number[]; who: string; text: string; count: number };
/** Coupure du jeu : un tour perdu d'une entité, avec les indices qui la signalent (`AI_ERROR`, `erreur 101`, `COUPURE [jeu]`,
 * `[Guard]`) et le texte du premier indice du journal. Pour une coupure vue seulement au rechargement, `turn` est le tour du
 * rechargement : le tour perdu est avant. */
export type GameCutEvent = { turn: number; who: string; sources: string[]; text: string };

export type FightReport = {
  version: number;
  /** Ligne « Version : N (commit) — … » écrite par l'IA au premier tour, ou null. */
  aiVersion: string | null;
  entities: ReportEntity[];
  /** Recherches écourtées : l'IA arrête sa recherche pour tenir son budget (`COUPURE [livre]`…), regroupées par auteur et
   * origine (texte : le premier exemple). Normal : le tour est joué avec le meilleur plan trouvé. */
  searchCuts: ReportEvent[];
  /** Coupures du jeu : tour perdu, module rechargé ; une par tour et par entité, 64 au plus. */
  gameCuts: GameCutEvent[];
  /** Cartes de danger partielles : ligne `[Threat] … TRUNCATED` (garde-fou de l'IA), une par tour, regroupées par auteur. */
  threatPartial: ReportEvent[];
  /** Autres erreurs et avertissements du jeu sur le code de l'IA, regroupés par texte. */
  errors: ReportEvent[];
  warnings: ReportEvent[];
};

const NEW_TURN = 6;
/** Carte de danger incomplète, coupée par un garde-fou (`observeThreatMap`, `src/Brain/TurnObservation.ts` du dépôt d'IA). */
const THREAT_PARTIAL = /^\[Threat\] .*, TRUNCATED$/;
const MAX_EVENTS = 30;
const MAX_GAME_CUTS = 64;
const HISTORY = /^\[History\] T(\d+) TP (\d+)\/(\d+) MP (\d+)\/(\d+) dealt (\d+) taken (\d+)(?: passive \d+)?(?: \| (.*))?$/;
/** Erreur 101 du jeu : « Interruption de l'IA : trop d'opérations consommées ». */
const TOO_MUCH_OPS = 101;
/** Code 113 : lien vers la page d'aide, pas une erreur. */
const HELP_LINK = 113;

/** Message d'erreur du jeu : modèle français (`leekscript.json`, clés `error_<code>`) rempli par les paramètres. */
function errorText(entry: RawLogEntry, texts: Record<string, string>): string {
  const [, type, raw, code, params] = entry;
  if (type < 6 || type > 8 || typeof code !== "number") return String(raw ?? "").trim();
  const model = texts[`error_${code}`] ?? `erreur ${code} du jeu`;
  const filled = model.replace(/\{(\d+)\}/g, (_, i) => String((Array.isArray(params) ? params[Number(i)] : null) ?? "?"));
  return [filled, String(raw ?? "").trim()].filter(Boolean).join(" — ");
}

function push(list: ReportEvent[], turn: number, who: string, text: string, key: (e: ReportEvent) => boolean = (e) => e.text === text) {
  const same = list.find((e) => key(e) && e.who === who);
  if (same) {
    same.count++;
    if (!same.turns.includes(turn) && same.turns.length < 64) same.turns.push(turn);
  } else if (list.length < MAX_EVENTS) list.push({ turns: [turn], who, text, count: 1 });
}

/**
 * Rapport d'un combat à partir de son détail et du journal de l'IA. `names` : nos poireaux ; leurs bulbes sont rattachés.
 * Sans journal (`logs` null), seules les entités sont rendues, sans tours. `texts` : messages d'erreur du jeu
 * (`leekscript.json`) ; `entityNames` : noms français des bulbes (`entity.json`).
 */
export function fightReport(
  fight: any, logs: RawFightLogs | null, names: string[], texts: Record<string, string>, entityNames: Record<string, string> = {},
): FightReport {
  const data = fight?.data ?? {};
  const leeks: any[] = Array.isArray(data.leeks) ? data.leeks : [];
  const byId = new Map(leeks.map((l) => [l.id, l]));
  const ours = leeks.filter((l) => !l.summon && names.includes(l.name));
  const ourIds = new Set(ours.map((l) => l.id));
  const isOurs = (l: any) => ourIds.has(l.id) || (l.summon === true && ourIds.has(l.owner));
  const entities = new Map<number, ReportEntity>(
    leeks.filter(isOurs).map((l) => [l.id, {
      entity: l.id, name: l.summon ? (entityNames[l.name] ?? String(l.name)) : String(l.name), summonOf: l.summon ? String(byId.get(l.owner)?.name ?? "?") : null, turns: [],
    }]),
  );
  const ownerOf = (id: number) => (byId.get(id)?.summon === true ? Number(byId.get(id).owner) : id);
  // Entité d'un adversaire : ses coupures ne comptent pas. Une entité absente du combat est gardée (journal de notre IA).
  const theirs = (id: number) => byId.has(id) && !entities.has(id);
  const nameOf = (id: number) => {
    const e = entities.get(id) ?? (byId.get(id) ? { name: String(byId.get(id).name), summonOf: null } : null);
    if (!e) return `entité ${id}`;
    return e.summonOf ? `${e.name} (bulbe de ${e.summonOf})` : e.name;
  };
  // Tour de chaque action : dernier NEW_TURN à cet indice ou avant.
  const starts: [number, number][] = [];
  (Array.isArray(data.actions) ? data.actions : []).forEach((a: any, i: number) => {
    if (Array.isArray(a) && a[0] === NEW_TURN) starts.push([i, Number(a[1])]);
  });
  const turnAt = (action: number) => {
    let t = 1;
    for (const [i, n] of starts) {
      if (i > action) break;
      t = n;
    }
    return t;
  };
  const report: FightReport = {
    version: REPORT_VERSION, aiVersion: null, entities: [], searchCuts: [], gameCuts: [], threatPartial: [], errors: [], warnings: [],
  };
  const signals: GameCutSignal[] = [];
  const signal = (kind: GameCutSignal["kind"], source: string, entity: number, turn: number, text = "") =>
    signals.push({ kind, source, entity, owner: ownerOf(entity), turn, text: text.slice(0, 400) });
  (Array.isArray(data.actions) ? data.actions : []).forEach((a: any, i: number) => {
    if (Array.isArray(a) && a[0] === ACTION_AI_ERROR && entities.has(a[1])) signal("direct", "AI_ERROR", a[1], turnAt(i));
  });
  for (const farmer of Object.values(logs ?? {})) {
    const actions = Object.keys(farmer ?? {}).map(Number).sort((a, b) => a - b);
    for (const a of actions) {
      const turn = turnAt(a);
      for (const entry of farmer[String(a)] ?? []) {
        if (!Array.isArray(entry) || entry.length < 2) continue;
        const [entity, type] = entry;
        const text = String(entry[2] ?? "").trim();
        if (type === 1 || type === 4) {
          if (text.startsWith("Version :")) report.aiVersion ??= text.slice(0, 300);
          const h = HISTORY.exec(text);
          const e = entities.get(entity);
          if (h && e) {
            const n = (i: number) => Number(h[i]);
            // Une ligne par tour (la dernière l'emporte), 100 tours au plus.
            const at = e.turns.findIndex((t) => t.turn === n(1));
            if (at >= 0) e.turns.splice(at, 1);
            else if (e.turns.length >= 100) continue;
            e.turns.push({
              turn: n(1), tpUsed: n(2), tpMax: n(3), mpUsed: n(4), mpMax: n(5), dealt: n(6), taken: n(7),
              actions: (h[8] ?? "").slice(0, 200),
            });
          } else if (!theirs(entity) && THREAT_PARTIAL.test(text)) {
            push(report.threatPartial, turn, nameOf(entity), "carte de danger partielle", () => true);
          } else if (!theirs(entity)) {
            const kind = classifyCut(text);
            if (kind === "jeu") {
              signal("reload", text.startsWith("[Guard]") ? "[Guard]" : "COUPURE [jeu]", entity, reloadTurn(text) ?? turn, text);
            } else if (kind === "ecourtee") {
              const origin = cutOrigin(text);
              push(report.searchCuts, turn, nameOf(entity), text.slice(0, 400), (e) => cutOrigin(e.text) === origin);
            }
          }
          continue;
        }
        if (entry[3] === HELP_LINK) continue;
        if (entry[3] === TOO_MUCH_OPS) {
          if (!theirs(entity)) signal("direct", "erreur 101", entity, turn, errorText(entry, texts));
        } else if (type === 3 || type === 8 || type === 6) push(report.errors, turn, nameOf(entity), errorText(entry, texts).slice(0, 400));
        else if (type === 2 || type === 7) push(report.warnings, turn, nameOf(entity), errorText(entry, texts).slice(0, 400));
      }
    }
  }
  report.gameCuts = mergeGameCuts(signals).slice(0, MAX_GAME_CUTS).map((c) => ({
    turn: c.turn, who: nameOf(c.entity), sources: c.sources, text: c.text,
  }));
  report.entities = [...entities.values()];
  return report;
}

/**
 * Résumé d'un rapport, rangé dans le combat (`fights/{id}.fightReport`) : version, recherches écourtées (auteur, nombre),
 * coupures du jeu (auteur, tour) et PT de chacun de nos poireaux hors bulbes (`tp` : tours relevés, PT non dépensés). Un
 * ancien rapport (`cuts`, `interruptions`) garde ces deux listes (auteur, nombre). Accepte un rapport complet de toute
 * version ou un résumé (résultat identique : idempotent). Le détail reste dans `fightReports/{id}`.
 */
export type ReportSummary = {
  version?: number;
  searchCuts?: { who: string; count: number }[];
  gameCuts?: { who: string; turn: number }[];
  threatPartial?: { who: string; count: number }[];
  cuts?: { who: string; count: number }[];
  interruptions?: { who: string; count: number }[];
  tp: { who: string; turns: number; tpLost: number }[];
};

const SUMMARY_KEYS = new Set(["version", "searchCuts", "gameCuts", "threatPartial", "cuts", "interruptions", "tp"]);

/** Le rapport rangé est déjà un résumé (`reportSummary`), sans détail. */
export function isReportSummary(r: any): boolean {
  return !!r && typeof r === "object" && Array.isArray(r.tp) && Object.keys(r).every((k) => SUMMARY_KEYS.has(k));
}

export function reportSummary(r: any): ReportSummary {
  const list = (k: string): any[] => (Array.isArray(r?.[k]) ? r[k] : []);
  const finite = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : null);
  const counted = (k: string) => list(k).map((e) => ({ who: String(e?.who ?? ""), count: finite(e?.count) ?? 1 }));
  const out: ReportSummary = { tp: [] };
  if (finite(r?.version) != null) out.version = r.version;
  for (const k of ["searchCuts", "threatPartial", "cuts", "interruptions"] as const) if (Array.isArray(r?.[k])) out[k] = counted(k);
  if (Array.isArray(r?.gameCuts)) out.gameCuts = list("gameCuts").map((e) => ({ who: String(e?.who ?? ""), turn: finite(e?.turn) ?? 0 }));
  if (Array.isArray(r?.tp)) {
    out.tp = list("tp").map((e) => ({ who: String(e?.who ?? ""), turns: finite(e?.turns) ?? 0, tpLost: finite(e?.tpLost) ?? 0 }));
    return out;
  }
  for (const e of list("entities")) {
    if (e?.summonOf != null) continue;
    let turns = 0;
    let tpLost = 0;
    for (const t of Array.isArray(e?.turns) ? e.turns : []) {
      const used = finite(t?.tpUsed);
      const max = finite(t?.tpMax);
      if (used == null || max == null) continue;
      turns++;
      tpLost += Math.max(0, max - used);
    }
    out.tp.push({ who: String(e?.name ?? ""), turns, tpLost });
  }
  return out;
}
