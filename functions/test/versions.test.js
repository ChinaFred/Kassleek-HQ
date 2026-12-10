const test = require("node:test");
const assert = require("node:assert");
const { versionsOf, versionFilter, REPRISE } = require("../lib/versions.js");
const { rejectReason } = require("../lib/fightSet.js");

const f = (date, result, commit, extra = {}) => ({
  date: REPRISE + date, status: "done", type: 0, context: 2, result, us: [{ name: "K", talent: 1000 }], them: [{ name: "X", talent: 1000 }],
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
  // Exclusions de `versionHistory`, appliquées comme par `selectFights`.
  const filter = versionFilter(["K", "Interne"]);
  const reasons = fights.map((x) => rejectReason(x, filter));
  const kept = fights.filter((_, i) => reasons[i] == null);
  const h = versionsOf(kept, "K", reasons.filter((r) => r != null).length);
  assert.strictEqual(h.since, REPRISE);
  assert.strictEqual(h.excluded, 3);
  assert.deepStrictEqual(h.versions.map((v) => [v.number, v.all.n, v.all.observed, v.all.expected, v.all.gap]), [[1, 4, 1, 2, -1], [2, 4, 3.5, 2, 1.5]]);
  assert.deepStrictEqual([h.versions[1].solo.n, h.versions[1].fermier.n, h.versions[1].equipe.n], [3, 0, 1]);
  assert.strictEqual(h.versions[0].all.margin, 2); // 1,96 × √(4 × 0,25)
  assert.strictEqual(h.versions[0].vsPrevious, null);
  assert.deepStrictEqual(h.versions[1].vsPrevious, { per10: 6.3, margin10: 6.9 }); // (0,375 + 0,25) × 10 ; 1,96 × √(2 × 0,0625) × 10
  assert.strictEqual(h.talent.length, 8);
});

test("versions : le fermier a son groupe, compté sur le talent des fermiers ; résultat inconnu à part", () => {
  const h = versionsOf([
    f(1, "win", "a", { type: 1, usFarmerTalent: 1000, themFarmerTalent: 1000, us: [{ name: "K", talent: 10 }], them: [{ talent: 3000 }] }),
    f(2, "loss", "a", { type: 1, us: [{ name: "K", talent: 1000 }] }), // défi : pas de talent de fermier
    f(3, "win", "a", { type: 2 }),
    f(4, null, "a"),
  ], "K", 0);
  const v = h.versions[0];
  assert.deepStrictEqual(
    { n: v.fermier.n, total: v.fermier.total, wins: v.fermier.wins, losses: v.fermier.losses, expected: v.fermier.expected },
    { n: 1, total: 2, wins: 1, losses: 1, expected: 0.5 },
  );
  assert.deepStrictEqual([v.solo.unknown, v.solo.total, v.equipe.n, v.all.n, v.all.unknown], [1, 0, 1, 2, 1]);
});
