const test = require("node:test");
const assert = require("node:assert");
const { botsFor, outcomeOf, addOutcome, opsPerTurnOf, testOptions, scenarioList } = require("../lib/testFights.js");

test("robots : solo à tour de rôle, solo fixe", () => {
  assert.deepStrictEqual([0, 1, 2, 3, 4, 5, 6].map((i) => botsFor("solo", 1, null, i)[0]), [-1, -2, -3, -4, -5, -6, -1]);
  assert.deepStrictEqual(botsFor("solo", 1, -4, 3), [-4]);
});

test("robots : fermier et équipe, distincts, autant que nos poireaux, 6 au plus", () => {
  let seed = 7;
  const rand = () => ((seed = (seed * 16807) % 2147483647) / 2147483647);
  for (let i = 0; i < 50; i++) {
    const four = botsFor("farmer", 4, null, i, rand);
    assert.strictEqual(four.length, 4);
    assert.strictEqual(new Set(four).size, 4);
    assert.ok(four.every((b) => b >= -6 && b <= -1));
  }
  const six = botsFor("team", 9, null, 0, rand);
  assert.deepStrictEqual([...six].sort((a, b) => a - b), [-6, -5, -4, -3, -2, -1]);
});

test("options : robot fixe en solo seulement, graine bornée", () => {
  assert.deepStrictEqual(testOptions("solo", { bot: -2, botAi: "normal", seed: 42 }), { bot: -2, botAi: "normal", seed: 42, ai: null, opponent: null });
  assert.deepStrictEqual(testOptions("farmer", {}), { bot: null, botAi: "lambda", seed: null, ai: null, opponent: null });
  assert.strictEqual(testOptions("solo", { opponent: 136559, botAi: "Tests/Test_Tank.ts" }).botAi, "Tests/Test_Tank.ts");
  assert.strictEqual(testOptions("solo", { opponent: 136559, botAi: "expert" }).botAi, "lambda");
  assert.throws(() => testOptions("farmer", { opponent: 136559 }));
  assert.throws(() => testOptions("solo", { opponent: 136559, bot: -1 }));
  assert.strictEqual(testOptions("solo", { ai: "Tests/Test_Offensif.ts" }).ai, "Tests/Test_Offensif.ts");
  assert.throws(() => testOptions("solo", { ai: "Main/Kassbi_Book.ts" }));
  assert.throws(() => testOptions("solo", { ai: "Tests/../x.ts" }));
  assert.strictEqual(testOptions("solo", { botAi: "confirmed" }).botAi, "confirmed");
  assert.strictEqual(testOptions("solo", { botAi: "expert" }).botAi, "expert");
  assert.strictEqual(testOptions("solo", { botAi: "toString" }).botAi, "lambda");
  assert.strictEqual(testOptions("solo", { botAi: "Tests/Test_Tank.ts" }).botAi, "Tests/Test_Tank.ts");
  assert.strictEqual(testOptions("solo", { botAi: "Tests/../Main/x.ts" }).botAi, "lambda");
  const { robotAiPath } = require("../lib/testFights.js");
  assert.strictEqual(robotAiPath("expert"), "/expert");
  assert.strictEqual(robotAiPath("Tests/Test_Tank.ts"), "Tests/Test_Tank.ts");
  assert.throws(() => testOptions("farmer", { bot: -1 }));
  assert.throws(() => testOptions("solo", { bot: -7 }));
  assert.throws(() => testOptions("solo", { seed: 0 }));
  assert.throws(() => testOptions("solo", { seed: 2147483648 }));
});

const report = (over = {}) => ({ version: 2, aiVersion: null, entities: [], searchCuts: [], gameCuts: [], errors: [], warnings: [], ...over });
const ev = { turns: [3], who: "Kassbi", text: "x", count: 4 };
const pick = (o) => [o.searchCuts, o.gameCuts];
const cut = { turn: 3, who: "Kassbi", sources: ["AI_ERROR"], text: "" };

test("bilan d'un combat : V/N/D, recherches écourtées, coupures du jeu, erreur", () => {
  assert.deepStrictEqual(outcomeOf(1, report(), 5000), { result: "win", opsPerTurn: 5000, searchCuts: 0, gameCuts: 0, error: false });
  assert.strictEqual(outcomeOf(2, report(), null).result, "loss");
  assert.strictEqual(outcomeOf(0, report(), null).result, "draw");
  assert.deepStrictEqual(pick(outcomeOf(1, report({ searchCuts: [ev] }), null)), [4, 0]);
  assert.deepStrictEqual(pick(outcomeOf(1, report({ gameCuts: [cut, { ...cut, turn: 5 }] }), null)), [0, 2]);
  assert.strictEqual(outcomeOf(1, report({ errors: [ev] }), null).error, true);
  assert.deepStrictEqual(outcomeOf(2, null, null), { result: "loss", opsPerTurn: null, searchCuts: 0, gameCuts: 0, error: false });
});

test("bilan de la série : compteurs et maximum d'opérations par tour", () => {
  let t = { played: 0, wins: 0, draws: 0, losses: 0, searchCuts: 0, gameCuts: 0, errors: 0, opsMaxTurn: null };
  t = addOutcome(t, { result: "win", searchCuts: 5, gameCuts: 1, error: false, opsPerTurn: 800 });
  t = addOutcome(t, { result: "draw", searchCuts: 0, gameCuts: 0, error: true, opsPerTurn: null });
  t = addOutcome(t, { result: "loss", searchCuts: 2, gameCuts: 0, error: false, opsPerTurn: 1200 });
  assert.deepStrictEqual(t, { played: 3, wins: 1, draws: 1, losses: 1, searchCuts: 7, gameCuts: 1, errors: 1, opsMaxTurn: 1200 });
});

test("opérations par tour : total de data.ops divisé par les tours du poireau", () => {
  const f = { report: { duration: 10 }, data: { leeks: [{ id: 0, name: "Kassbi" }, { id: 1, name: "Domingo" }, { id: 2, name: "bulbe", summon: true, owner: 0 }], ops: { 0: 9000, 1: 99999, 2: 50000 } } };
  assert.strictEqual(opsPerTurnOf(f, ["Kassbi"], { leeks: [{ name: "Kassbi", turns: 4 }] }), 2250);
  assert.strictEqual(opsPerTurnOf(f, ["Kassbi"], null), 900);
  assert.strictEqual(opsPerTurnOf({ data: { leeks: [] } }, ["Kassbi"], null), null);
});

test("scénarios : objet ou liste", () => {
  assert.deepStrictEqual(scenarioList({ scenarios: { 5: { id: 5 } } }), [{ id: 5 }]);
  assert.deepStrictEqual(scenarioList({ scenarios: [{ id: 6 }] }), [{ id: 6 }]);
  assert.deepStrictEqual(scenarioList(null), []);
});
