const test = require("node:test");
const assert = require("node:assert");
const { stageOf, tournamentRows, aiHistoryRows, signatureOf, entityFights } = require("../lib/classicTournaments");

test("stageOf : tour de l'élimination, vainqueur, en cours", () => {
  assert.deepStrictEqual(stageOf([-1]), { wins: 0, stage: "Seizièmes", done: true });
  assert.deepStrictEqual(stageOf([1, 1, -1]), { wins: 2, stage: "Quarts", done: true });
  assert.deepStrictEqual(stageOf([1, 1, 1, 1, -1]), { wins: 4, stage: "Finale", done: true });
  assert.deepStrictEqual(stageOf([1, 1, 1, 1, 1]), { wins: 5, stage: "Vainqueur", done: true });
  assert.deepStrictEqual(stageOf([1]), { wins: 1, stage: "En cours", done: false });
});

test("tournamentRows : lignes de l'entité seulement, entrées mal formées écartées", () => {
  const rows = tournamentRows("solo", 103947, "Kassbi", [
    { id: 120878, date: 1797158706, rounds: { 103947: [1, 1, -1] } },
    { id: 120900, date: 1797158999, rounds: { 999: [1] } },
    { id: "x", date: 1, rounds: { 103947: [1] } },
    null,
  ]);
  assert.deepStrictEqual(rows, [{ kind: "solo", entityId: 103947, entityName: "Kassbi", tournamentId: 120878, date: 1797158706, rounds: [1, 1, -1], wins: 2, stage: "Quarts", done: true }]);
  assert.deepStrictEqual(tournamentRows("team", 1, "x", { error: 1 }), []);
});

test("aiHistoryRows : rang général et places par manche (1 à 6), semaine sans classement écartée", () => {
  const rows = aiHistoryRows([
    { id: 8, week: "2026-12-07", finished: true, rounds: [{ mode: 1, position: 11, ranked: 161 }, { mode: 4, position: null }], position: 56, ranked: 170, points: 635 },
    { id: 14, week: "2026-12-14", finished: false, rounds: [{ position: null }], position: null },
  ]);
  assert.deepStrictEqual(rows, [{ weekId: 8, week: "2026-12-07", finished: true, position: 56, participants: 170, total: 635, places: { 1: 11 } }]);
  assert.strictEqual(signatureOf(rows), signatureOf(JSON.parse(JSON.stringify(rows))));
  assert.notStrictEqual(signatureOf(rows), signatureOf([]));
});

test("entityFights : un combat par tour joué par l'entité, résultat et adversaire", () => {
  const c = (id, name, win) => ({ id, name, win });
  const t = { tournament: { rounds: {
    sixteenths: [{ fight: "/fight/11", contestants: [c(5, "Autre", true), c(6, "X", false)], draw: false },
      { fight: "/fight/12", contestants: [c(103947, "Kassbi", true), c(7, "NyaMeow (83)", false)], draw: false }],
    eighths: [{ fight: "/fight/21", contestants: [c(8, "Liko (128)", false), c(103947, "Kassbi", false)], draw: true }],
    quarters: [{ fight: null, contestants: [c(103947, "Kassbi", false), null] }],
    semifinals: null,
  } } };
  assert.deepStrictEqual(entityFights(t, 103947), [
    { round: 0, stage: "Seizièmes", fightId: 12, result: "win", opponent: "NyaMeow (83)" },
    { round: 1, stage: "Huitièmes", fightId: 21, result: "draw", opponent: "Liko (128)" },
  ]);
  assert.deepStrictEqual(entityFights({ error: 1 }, 1), []);
});
