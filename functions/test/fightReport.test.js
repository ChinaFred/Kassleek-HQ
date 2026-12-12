const test = require("node:test");
const assert = require("node:assert");
const { fightReport, isReportSummary, reportSummary, REPORT_VERSION } = require("../lib/fightReport.js");

const fight = { data: {
  leeks: [{ id: 0, name: "Kassbi" }, { id: 1, name: "Adversaire" }, { id: 2, name: "bulbe", summon: true, owner: 0 }],
  actions: [[6, 1], [7, 0], [6, 2], [7, 0], [6, 3]],
} };

test("rapport : tours, bulbe rattaché, recherche écourtée, coupure du jeu, erreur traduite", () => {
  const logs = { 98: {
    1: [[0, 1, "Version : 3 (1a77a01) — x"], [0, 1, "[History] T1 TP 4/10 MP 5/6 dealt 12 taken 0 passive 0 | move:5:-"]],
    2: [[0, 4, "COUPURE [livre] : garde de temps atteinte", 0xff0000], [2, 1, "[History] T2 TP 2/2 MP 0/3 dealt 5 taken 1 passive 0"]],
    3: [[0, 8, "", 101, [null]], [0, 6, "", 113, ["too_much_ops"]], [0, 8, "", 100, ["x"]], [0, 8, "", 100, ["x"]]],
    4: [[1, 1, "[History] T3 TP 9/9 MP 0/0 dealt 0 taken 0"]],
  } };
  const r = fightReport(fight, logs, ["Kassbi"], { error_101: "Trop d'opérations.", error_100: "Valeur invalide : {0}" }, { bulbe: "Bulbe" });
  assert.strictEqual(r.aiVersion, "Version : 3 (1a77a01) — x");
  assert.deepStrictEqual(r.entities.map((e) => [e.name, e.summonOf, e.turns.length]), [["Kassbi", null, 1], ["Bulbe", "Kassbi", 1]]);
  assert.deepStrictEqual(r.entities[0].turns[0], { turn: 1, tpUsed: 4, tpMax: 10, mpUsed: 5, mpMax: 6, dealt: 12, taken: 0, actions: "move:5:-" });
  assert.deepStrictEqual(r.searchCuts, [{ turns: [2], who: "Kassbi", text: "COUPURE [livre] : garde de temps atteinte", count: 1 }]);
  assert.deepStrictEqual(r.gameCuts, [{ turn: 2, who: "Kassbi", sources: ["erreur 101"], text: "Trop d'opérations." }]);
  assert.deepStrictEqual(r.errors, [{ turns: [2], who: "Kassbi", text: "Valeur invalide : x", count: 2 }]);
});

test("rapport sans journal : entités sans tours", () => {
  const r = fightReport(fight, null, ["Kassbi"], {});
  assert.deepStrictEqual(r.entities.map((e) => e.turns.length), [0, 0]);
  assert.strictEqual(r.searchCuts.length + r.errors.length + r.gameCuts.length, 0);
});

test("résumé rangé dans le combat : coupures (auteur, nombre ou tour), PT par poireau hors bulbes, idempotent", () => {
  const full = {
    version: REPORT_VERSION, aiVersion: "Version : 3",
    entities: [
      { entity: 0, name: "Kassbi", summonOf: null, turns: [{ turn: 1, tpUsed: 4, tpMax: 10, actions: "x" }, { turn: 2, tpUsed: 10, tpMax: 10, actions: "" }] },
      { entity: 2, name: "Bulbe", summonOf: "Kassbi", turns: [{ turn: 1, tpUsed: 0, tpMax: 5 }] },
    ],
    searchCuts: [{ turns: [2], who: "Kassbi", text: "COUPURE [livre] : garde", count: 3 }],
    gameCuts: [{ turn: 4, who: "Bulbe (bulbe de Kassbi)", sources: ["AI_ERROR"], text: "Trop d'opérations." }],
    errors: [{ turns: [1], who: "Kassbi", text: "x", count: 1 }], warnings: [],
  };
  const s = reportSummary(full);
  assert.deepStrictEqual(s, {
    version: REPORT_VERSION,
    searchCuts: [{ who: "Kassbi", count: 3 }],
    gameCuts: [{ who: "Bulbe (bulbe de Kassbi)", turn: 4 }],
    tp: [{ who: "Kassbi", turns: 2, tpLost: 6 }],
  });
  assert.strictEqual(isReportSummary(full), false);
  assert.strictEqual(isReportSummary(s), true);
  assert.deepStrictEqual(reportSummary(s), s);
  // Le rapport complet n'est pas modifié par le résumé.
  assert.strictEqual(full.entities[0].turns[0].actions, "x");
});

test("résumé d'un ancien rapport : listes cuts et interruptions gardées, sans version", () => {
  const s = reportSummary({ cuts: [{ who: "A", count: 2, text: "COUPURE" }], interruptions: [{ who: "A" }] });
  assert.deepStrictEqual(s, { cuts: [{ who: "A", count: 2 }], interruptions: [{ who: "A", count: 1 }], tp: [] });
  assert.strictEqual(isReportSummary(null), false);
});

test("cartes de danger partielles : lignes [Threat] … TRUNCATED de nos entités, une par tour, résumé compté", () => {
  const logs = { 98: {
    1: [[0, 1, "[Threat] 40/120 cells, danger max 300.0 min 0.0, safest (1,2), 2 armed enemies, 80 pairs, 30 LoS, TRUNCATED"]],
    2: [[0, 1, "[Threat] 120/120 cells, danger max 300.0 min 0.0, safest (1,2), 2 armed enemies, 80 pairs, 30 LoS"]],
    3: [[0, 1, "[Threat] 10/120 cells, danger max 3.0 min 0.0, safest none, 1 armed enemies, 8 pairs, 3 LoS, TRUNCATED"],
      [1, 1, "[Threat] 1/2 cells, danger max 3.0 min 0.0, safest none, 1 armed enemies, 8 pairs, 3 LoS, TRUNCATED"]],
  } };
  const r = fightReport(fight, logs, ["Kassbi"], {});
  assert.deepStrictEqual(r.threatPartial, [{ turns: [1, 2], who: "Kassbi", text: "carte de danger partielle", count: 2 }]);
  assert.deepStrictEqual(r.searchCuts, []);
  assert.deepStrictEqual(reportSummary(r).threatPartial, [{ who: "Kassbi", count: 2 }]);
});
