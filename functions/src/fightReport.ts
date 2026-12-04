/**
 * Rapport détaillé d'un combat (page « Analyse du combat ») : tour par tour de nos poireaux et de leurs bulbes, coupures,
 * erreurs de l'IA. Lu dans le détail du combat (`fight/get`, public) et dans le journal de l'IA (`fight/get-logs`, session
 * du compte du combat). Fonctions pures testées par `test/fightReport.test.js` ; la fonction serveur est dans `analysis.ts`.
 */

/** Version du rapport : à incrémenter quand une règle change, pour que les combats déjà rapportés soient recalculés. */
export const REPORT_VERSION = 1;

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

export type FightReport = {
  version: number;
  /** Ligne « Version : N (commit) — … » écrite par l'IA au premier tour, ou null. */
  aiVersion: string | null;
  entities: ReportEntity[];
  /** Calcul du plan arrêté avant la fin (ligne `COUPURE` de l'IA) : le tour est joué avec le meilleur plan trouvé. */
  cuts: ReportEvent[];
  /** IA interrompue par le jeu (trop d'opérations) : le reste du tour est perdu. */
  interruptions: ReportEvent[];
  /** Autres erreurs et avertissements du jeu sur le code de l'IA, regroupés par texte. */
  errors: ReportEvent[];
  warnings: ReportEvent[];
};

const NEW_TURN = 6;
const MAX_EVENTS = 30;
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

function push(list: ReportEvent[], turn: number, who: string, text: string) {
  const same = list.find((e) => e.text === text && e.who === who);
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
    version: REPORT_VERSION, aiVersion: null, entities: [], cuts: [], interruptions: [], errors: [], warnings: [],
  };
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
            // Une ligne par tour (la dernière l'emporte), 100 tours au plus : le rapport est rangé dans le combat.
            const at = e.turns.findIndex((t) => t.turn === n(1));
            if (at >= 0) e.turns.splice(at, 1);
            else if (e.turns.length >= 100) continue;
            e.turns.push({
              turn: n(1), tpUsed: n(2), tpMax: n(3), mpUsed: n(4), mpMax: n(5), dealt: n(6), taken: n(7),
              actions: (h[8] ?? "").slice(0, 200),
            });
          } else if (text.startsWith("COUPURE")) {
            push(report.cuts, turn, nameOf(entity), text.slice(0, 400));
          }
          continue;
        }
        if (entry[3] === HELP_LINK) continue;
        if (entry[3] === TOO_MUCH_OPS) push(report.interruptions, turn, nameOf(entity), errorText(entry, texts).slice(0, 400));
        else if (type === 3 || type === 8 || type === 6) push(report.errors, turn, nameOf(entity), errorText(entry, texts).slice(0, 400));
        else if (type === 2 || type === 7) push(report.warnings, turn, nameOf(entity), errorText(entry, texts).slice(0, 400));
      }
    }
  }
  report.entities = [...entities.values()];
  return report;
}
