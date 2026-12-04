const test = require("node:test");
const assert = require("node:assert");
const { effectValue, itemValues, usageByItem, replacementProblem } = require("../lib/gameRules.js");

test("valeur réelle : soin × sagesse, critique moyen ; effet brut : critique seul", () => {
  // Soin 40 à 50 (moyenne 45), sagesse 100 → × 2 ; agilité 0 : pas de critique.
  assert.deepStrictEqual(effectValue({ id: 2, value1: 40, value2: 10 }, { wisdom: 100 }), { id: 2, stat: "wisdom", moyenne: 90 });
  // Dégâts 10, force 50 → 15 ; agilité 500 → critique moyen 1 + 0,3 × 0,5 = 1,15 → 17,25.
  assert.strictEqual(effectValue({ id: 1, value1: 10, value2: 0 }, { strength: 50, agility: 500 }).moyenne, 17.3);
  // Effet brut (32) : agilité seulement.
  assert.strictEqual(effectValue({ id: 32, value1: 10, value2: 0 }, { resistance: 300, agility: 1000 }).moyenne, 13);
  assert.strictEqual(itemValues({ cost: 3, effects: [{ id: 2, value1: 40, value2: 10 }] }, { wisdom: 100 }).principalParPT, 30);
});

test("usage par objet et garde du remplacement", () => {
  const rows = [
    ...Array.from({ length: 8 }, () => ({ result: "win", uses: { chip_1: 2 } })),
    ...Array.from({ length: 4 }, () => ({ result: "loss", uses: { chip_2: 1 } })),
    { result: "loss", uses: null },
  ];
  const u = usageByItem(rows);
  assert.strictEqual(u.combats, 12);
  assert.deepStrictEqual(u.objets.chip_1, { partCombats: 67, parCombat: 1.3, partVictoires: 100, partDefaites: 0 });
  const heal = (v) => ({ cost: 3, effects: [{ id: 2, value1: v, value2: 0 }] });
  const dmg = { cost: 3, effects: [{ id: 1, value1: 100, value2: 0 }] };
  const stats = { wisdom: 0, strength: 0 };
  // Puce servie dans 67 % des combats : retirée pour un autre effet → refusé ; pour un meilleur soin par PT → accepté.
  assert.match(replacementProblem({ key: "chip_1", name: "A", info: heal(30) }, { name: "B", info: dmg }, u, stats), /67 %/);
  assert.strictEqual(replacementProblem({ key: "chip_1", name: "A", info: heal(30) }, { name: "B", info: heal(60) }, u, stats), null);
  // Puce peu servie (33 %) : pas de garde.
  assert.strictEqual(replacementProblem({ key: "chip_2", name: "A", info: heal(30) }, { name: "B", info: dmg }, u, stats), null);
});
