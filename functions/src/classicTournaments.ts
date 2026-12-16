import { createHash } from "node:crypto";

/**
 * Tournois du jeu (poireau, éleveur, équipe) et historique du tournoi d'IA, lus dans ce que la synchro lit déjà
 * (`farmer/get`, `leek/get`) plus `team/get` : Leek Wars n'y garde que les 6 ou 7 derniers tournois, HQ les garde tous dans
 * `classicTournaments/{type}-{entité}-{tournoi}` pour en suivre l'évolution (vue « Évolution » de l'onglet « Tournois »).
 * Un tournoi a 32 inscrits, donc 5 tours (vérifié sur les trois types le 2026-12-15) ; `rounds` : 1 par tour gagné, -1 au tour
 * perdu. Fonctions pures testées par `test/classicTournaments.test.js`.
 */

export type Kind = "solo" | "farmer" | "team";
const STAGES = ["Seizièmes", "Huitièmes", "Quarts", "Demi-finales", "Finale"];
/** Tournois gardés par entité et par lecture (Leek Wars en rend 6 ou 7). */
const MAX_PER_ENTITY = 20;

/** Stade atteint : tour de l'élimination, « Vainqueur » après 5 tours gagnés, « En cours » sinon. */
export function stageOf(rounds: number[]): { wins: number; stage: string; done: boolean } {
  const lost = rounds.findIndex((r) => r !== 1);
  const wins = lost < 0 ? rounds.length : lost;
  if (lost >= 0) return { wins, stage: STAGES[Math.min(lost, STAGES.length - 1)], done: true };
  return wins >= STAGES.length ? { wins: STAGES.length, stage: "Vainqueur", done: true } : { wins, stage: "En cours", done: false };
}

/** Lignes des tournois d'une entité (`tournaments` de `leek/get`, `farmer/get` ou `team/get`), bornées et typées. */
export function tournamentRows(kind: Kind, entityId: number, entityName: string, list: unknown): Record<string, any>[] {
  if (!Array.isArray(list)) return [];
  const rows: Record<string, any>[] = [];
  for (const t of list.slice(0, MAX_PER_ENTITY)) {
    const id = Number(t?.id), date = Number(t?.date);
    const raw = t?.rounds?.[String(entityId)];
    if (!Number.isInteger(id) || id <= 0 || !Number.isInteger(date) || date <= 0 || !Array.isArray(raw)) continue;
    const rounds = raw.slice(0, 8).filter((r: unknown) => r === 1 || r === 0 || r === -1) as number[];
    if (!rounds.length) continue;
    rows.push({ kind, entityId, entityName: String(entityName).slice(0, 60), tournamentId: id, date, rounds, ...stageOf(rounds) });
  }
  return rows;
}

/** Semaines du tournoi d'IA d'un fermier (`ai_tournament_history` de `farmer/get`) : rang général, classés, points, places. */
export function aiHistoryRows(history: unknown): Record<string, any>[] {
  if (!Array.isArray(history)) return [];
  const rows: Record<string, any>[] = [];
  for (const w of history.slice(0, 60)) {
    const weekId = Number(w?.id);
    if (!Number.isInteger(weekId) || weekId <= 0 || weekId > 5000) continue;
    const places: Record<string, number> = {};
    (Array.isArray(w.rounds) ? w.rounds.slice(0, 6) : []).forEach((r: any, i: number) => {
      if (Number.isInteger(r?.position) && r.position > 0) places[String(i + 1)] = r.position;
    });
    const position = Number.isInteger(w.position) && w.position > 0 ? w.position : null;
    if (position == null && !Object.keys(places).length) continue;
    rows.push({
      weekId, week: typeof w.week === "string" ? w.week.slice(0, 10) : null, finished: w.finished === true,
      position, participants: Number.isInteger(w.ranked) ? w.ranked : null, total: typeof w.points === "number" ? w.points : null, places,
    });
  }
  return rows;
}

/** Empreinte d'un relevé : la synchro (toutes les 10 minutes) n'écrit que si elle change. */
export const signatureOf = (rows: unknown): string => createHash("sha256").update(JSON.stringify(rows)).digest("hex").slice(0, 24);

const ROUND_KEYS = ["sixteenths", "eighths", "quarters", "semifinals", "finals"];

/**
 * Combats d'une entité dans un tournoi du jeu (réponse de `tournament/get/<id>`) : un par tour joué, dans l'ordre des tours,
 * avec l'adversaire et le résultat. Le contestant a pour id celui de l'entité (poireau, éleveur ou composition).
 */
export function entityFights(tournament: unknown, entityId: number): Record<string, any>[] {
  const t: any = (tournament as any)?.tournament ?? tournament;
  const out: Record<string, any>[] = [];
  ROUND_KEYS.forEach((key, round) => {
    const matches = t?.rounds?.[key];
    if (!Array.isArray(matches)) return;
    for (const m of matches.slice(0, 32)) {
      const cs = Array.isArray(m?.contestants) ? m.contestants : [];
      const me = cs.find((c: any) => c?.id === entityId);
      const fightId = Number(String(m?.fight ?? "").match(/(\d+)$/)?.[1]);
      if (!me || !Number.isInteger(fightId) || fightId <= 0) continue;
      const foe = cs.find((c: any) => c && c !== me);
      out.push({
        round, stage: STAGES[round], fightId,
        result: m.draw === true ? "draw" : me.win === true ? "win" : foe?.win === true ? "loss" : null,
        opponent: foe?.name ? String(foe.name).slice(0, 80) : null,
      });
    }
  });
  return out;
}
