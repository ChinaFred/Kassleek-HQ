const test = require("node:test");
const assert = require("node:assert");
const { versionsOf, REPRISE } = require("../lib/versions.js");

const f = (date, result, commit, extra = {}) => ({
  date, type: 0, context: 2, result, us: [{ name: "K", talent: 1000 }], them: [{ name: "X", talent: 1000 }],
  aiVersion: { commit, number: commit === "a" ? 1 : 2, version: `v ${commit}` }, ...extra,
});

test("versions : bilan par version, exclusions, comparaison avec la précédente, talent", () => {
  const fights = [
    f(1, "loss", "a"), f(2, "loss", "a"), f(3, "win", "a"), f(4, "loss", "a"),
    f(5, "win", "b"), f(6, "win", "b"), f(7, "win", "b", { type: 2 }), f(8, "draw", "b"),
    f(9, "win", "b", { context: 0 }), // test
    f(10, "win", "b", { type: 3 }), // battle royale
    f(11, "win", "b", { them: [{ name: "Interne", talent: 1000 }] }), // contre un de nos poireaux
  ];
  const h = versionsOf(fights, "K", ["K", "Interne"]);
  assert.strictEqual(h.since, REPRISE);
  assert.strictEqual(h.excluded, 3);
  assert.deepStrictEqual(h.versions.map((v) => [v.number, v.all.n, v.all.observed, v.all.expected, v.all.gap]), [[1, 4, 1, 2, -1], [2, 4, 3.5, 2, 1.5]]);
  assert.deepStrictEqual([h.versions[1].solo.n, h.versions[1].equipe.n], [3, 1]);
  assert.strictEqual(h.versions[0].all.margin, 2); // 1,96 × √(4 × 0,25)
  assert.strictEqual(h.versions[0].vsPrevious, null);
  assert.deepStrictEqual(h.versions[1].vsPrevious, { per10: 6.3, margin10: 6.9 }); // (0,375 + 0,25) × 10 ; 1,96 × √(2 × 0,0625) × 10
  assert.strictEqual(h.talent.length, 8);
});
