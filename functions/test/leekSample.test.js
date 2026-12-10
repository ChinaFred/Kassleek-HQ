const test = require("node:test");
const assert = require("node:assert");
const { sameEquipment, median, opponentProfile } = require("../lib/leekSample.js");
const { indicatorsOf, costOfCatalog } = require("../lib/indicators.js");
const fight = require("./fixtures/fight-55193168.json");

test("même équipement : ensembles d'ids, ordre indifférent ; non rangé → inconnu", () => {
  const leek = { weapons: [{ template: 38 }, { template: 37 }], chips: [{ template: 7 }, { template: 3 }] };
  assert.strictEqual(sameEquipment({ weapons: [37, 38], chips: [3, 7] }, leek), true);
  assert.strictEqual(sameEquipment({ weapons: [37], chips: [3, 7] }, leek), false);
  assert.strictEqual(sameEquipment(undefined, leek), null);
  assert.strictEqual(sameEquipment({ weapons: [37, 38] }, leek), null);
});

test("médiane : paire, impaire, valeurs non numériques écartées", () => {
  assert.deepStrictEqual(median([3, 1, 2]), { n: 3, mediane: 2 });
  assert.deepStrictEqual(median([4, 1, null, "x", 2, 3]), { n: 4, mediane: 2.5 });
  assert.deepStrictEqual(median([]), { n: 0, mediane: null });
});

test("boucliers adverses au moment de nos coups (combat 55193168), et profil des adversaires", () => {
  const costOf = costOfCatalog(fight.catalog);
  const p = indicatorsOf(fight, ["Poireautecteur"], costOf).leeks[0];
  const e = indicatorsOf(fight, ["Elmex"], costOf).leeks[0];
  // Les coups directs donnés par l'un sont ceux reçus par l'autre (combat en 1 contre 1).
  assert.deepStrictEqual([p.hitsOut, p.hitsIn, e.hitsOut, e.hitsIn], [142, 20, 20, 142]);
  // Casque et mur d'Elmex (résistance 40 : 21 absolu quand le casque est actif), moyennés sur les 142 coups de Poireautecteur.
  assert.deepStrictEqual([p.enemyAbsShield, p.enemyRelShield], [8.3, 4.6]);
  const fights = [
    { them: [{ level: 20, talent: 1000, stats: { life: 500 } }], indicators: { leeks: [p] } },
    { them: [{ level: 30, talent: 1200, stats: { life: 700 } }], indicators: { leeks: [{ ...p, hitsOut: 0, enemyAbsShield: 99 }] } },
    { them: [{ level: 40, talent: 1400, stats: { life: 900 } }], indicators: null },
  ];
  const o = opponentProfile(fights, "Poireautecteur");
  assert.deepStrictEqual([o.pv, o.niveau, o.talent], [{ n: 3, mediane: 700 }, { n: 3, mediane: 30 }, { n: 3, mediane: 1200 }]);
  // Combat sans coup donné ou sans indicateurs : pas compté dans les boucliers.
  assert.deepStrictEqual([o.bouclierAbsolu, o.bouclierRelatif], [{ n: 1, mediane: 8.3 }, { n: 1, mediane: 4.6 }]);
  assert.deepStrictEqual(o.coupsRecusParTour, { n: 2, mediane: 0.4 });
});
