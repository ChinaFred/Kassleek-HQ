const test = require("node:test");
const assert = require("node:assert");
const { eloVerdict, reduceLogs } = require("../lib/reviewData.js");

test("verdict Elo : talents égaux, 3 victoires sur 4", () => {
  const f = (result) => ({ result, us: [{ talent: 1000 }], them: [{ talent: 1000 }] });
  const v = eloVerdict([f("win"), f("win"), f("win"), f("loss"), { result: "win", us: [], them: [] }]);
  assert.deepStrictEqual({ n: v.n, observed: v.observed, expected: v.expected, gap: v.gap }, { n: 4, observed: 3, expected: 2, gap: 1 });
  assert.strictEqual(v.chance, 0.32); // variance 4 × 0,25 = 1, écart 1 : z = 1, p bilatéral ≈ 0,32
});

test("verdict Elo d'un combat fermier : talent des fermiers, pas la moyenne des poireaux", () => {
  const v = eloVerdict([{ type: 1, result: "win", usFarmerTalent: 1000, themFarmerTalent: 1000, us: [{ talent: 100 }], them: [{ talent: 2000 }] }]);
  assert.deepStrictEqual({ n: v.n, observed: v.observed, expected: v.expected }, { n: 1, observed: 1, expected: 0.5 });
  assert.strictEqual(eloVerdict([{ type: 1, result: "win", us: [{ talent: 1000 }], them: [{ talent: 1000 }] }]).n, 0);
});

test("journal réduit : lignes de décision, recherches écourtées et coupures du jeu, version, budget", () => {
  const raw = { 98: {
    10: [[1, 1, "Version : 3 (1a77a01) — x"], [1, 1, "[Book] beam 8.3: […]"], [1, 1, "COUPURE [livre] : …"], [1, 1, "[Book] chosen: [81>81 s 7.5]"]],
    12: [[1, 4, "COUPURE [jeu] : … module rechargé au tour 2. …"], [1, 1, "[Guard] context reloaded at turn 2: …"]],
    14: [[1, 1, "[History] T1 TP 4/10 MP 6/6 dealt 0 taken 0"], [1, 1, "[Speech] Greeting"]],
  } };
  const r = reduceLogs(raw);
  assert.strictEqual(r.version, "Version : 3 (1a77a01) — x");
  assert.strictEqual(r.searchCuts, 1);
  assert.strictEqual(r.gameCuts, 1);
  assert.deepStrictEqual(r.lines, ["e1 [Book] chosen: [81>81 s 7.5]", "e1 [History] T1 TP 4/10 MP 6/6 dealt 0 taken 0"]);
  const small = reduceLogs(raw, 50);
  assert.deepStrictEqual(small.lines, ["e1 [History] T1 TP 4/10 MP 6/6 dealt 0 taken 0"]);
  assert.strictEqual(small.truncated, true);
});
