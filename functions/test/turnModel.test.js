const test = require("node:test");
const assert = require("node:assert");
const { expectedHit, bestRegime, turnType, modelItem, unmodeled, knapsack } = require("../lib/turnModel.js");
const catalog = require("./fixtures/catalog-items.json");

// Objets réels du jeu (chip/get-all, weapon/get-all, décembre 2026), au format de meta/catalog.
const m = (key) => modelItem(key, catalog[key]);
const none = { absolu: 0, relatif: 0 };
// Poireautecteur au combat 55193168 (fixture) : force 20, sagesse 100, agilité 40, 10 PT.
const lvl20 = { life: 477, strength: 20, wisdom: 100, agility: 40, resistance: 0, science: 0, magic: 0, tp: 10 };

test("coup moyen après boucliers : sans bouclier, absorbé, à moitié absorbé", () => {
  // Sans bouclier ni critique : moyenne (10 + 20) / 2 = 15.
  assert.strictEqual(expectedHit(10, 10, 1, none, 0), 15);
  // Bouclier absolu 30 : tout est absorbé.
  assert.strictEqual(expectedHit(10, 10, 1, { absolu: 30, relatif: 0 }, 0), 0);
  // Absolu 15 : x de -5 à 5 uniforme, E[max(0, x)] = 5² / (2 × 10) = 1,25.
  assert.strictEqual(expectedHit(10, 10, 1, { absolu: 15, relatif: 0 }, 0), 1.25);
  // Relatif 50 % puis absolu 0 : moitié ; critique certain : × 1,3.
  assert.strictEqual(expectedHit(10, 10, 1, { absolu: 0, relatif: 50 }, 1), 7.5 * 1.3);
});

test("tour type vérifié à la main : mitraillette, pistolet, roche, étincelle, caillou, 10 PT", () => {
  const items = ["weapon_38", "weapon_37", "chip_7", "chip_18", "chip_19"].map(m);
  // Sans bouclier : mitraillette (4 PT, 3 × 12,5 × 1,2 × 1,012 = 45,54) deux fois, gardée en main d'un tour à l'autre (pas de
  // PT de changement en régime), puis caillou (2 PT, 18 × 1,2 × 1,012 = 21,86) : 112,9 par tour.
  assert.deepStrictEqual(bestRegime(items, lvl20, none, "degats"), { value: 112.9, uses: { weapon_38: 2, chip_19: 1 } });
  // Boucliers 10 absolu, 5 % relatif : la mitraillette ne passe plus (≈ 4 par balle). Roche 34,42 + étincelle 3,88
  // + caillou 11,57 (E[max(0, x)] avec critique 4 %) = 49,9.
  assert.deepStrictEqual(bestRegime(items, lvl20, { absolu: 10, relatif: 5 }, "degats"),
    { value: 49.9, uses: { chip_7: 1, chip_18: 1, chip_19: 1 } });
});

test("recharge : un usage tous les N tours ; bouclier à durée non cumulable", () => {
  // Casque : 15 absolu pendant 2 tours, recharge 3 → actif 2 tours sur 3 : 15 × 1,012 × 2/3 = 10,1.
  const r = bestRegime([m("chip_21")], lvl20, none, "bouclierAbsolu");
  assert.deepStrictEqual(r, { value: 10.1, uses: { chip_21: 0.33 } });
  // Recharge 1 (bandage) : chaque tour, une fois.
  assert.deepStrictEqual(bestRegime([m("chip_3")], lvl20, none, "soin").uses, { chip_3: 1 });
});

test("poison cumulable : chaque lancer compte toute sa durée", () => {
  // Venin : 15 à 20 × 1,5 (magie 50) pendant 3 tours, cumulable, recharge 1 : 17,5 × 1,5 × 3 = 78,75 par tour.
  const r = bestRegime([m("chip_97")], { ...lvl20, agility: 0, magic: 50 }, none, "degats");
  assert.deepStrictEqual(r, { value: 78.8, uses: { chip_97: 1 } });
});

test("boost de force tenu actif quand il rapporte, et soin rendu à la cible d'une arme de dégâts", () => {
  const s = { ...lvl20, agility: 0, tp: 8 };
  // Roche seule (5 PT) : 38,5 × 1,2 = 46,2. Avec protéine (3 PT, +90 force pendant 2 tours, recharge 3) : les deux tiennent
  // dans 8 PT ; la roche passe à 38,5 × 2,1 = 80,85 les tours où la protéine agit (2 sur 3) : (80,85 × 2 + 46,2) / 3 = 69,3.
  assert.strictEqual(bestRegime([m("chip_7")], s, none, "degats").value, 46.2);
  const both = bestRegime([m("chip_7"), m("chip_8")], s, none, "degats");
  assert.strictEqual(both.value, 69.3);
  assert.strictEqual(both.uses.chip_8, 0.33);
  // Laser B : dégâts 50 à 60 et soin 50 à 60 sur la même cible (l'ennemi) : 55 × 1,2 − 55 × 2 (sagesse 100) < 0, jamais tiré.
  assert.strictEqual(bestRegime([m("weapon_60")], s, none, "degats").value, 0);
  assert.strictEqual(bestRegime([m("weapon_60")], s, none, "soin").value, 0);
});

test("effets non chiffrés : listés, jamais comptés pour zéro en silence", () => {
  // Bottes de cuir : +2 PM, type 31, hors modèle.
  assert.deepStrictEqual(unmodeled(m("chip_14")), { effets: [31], passifs: [], raison: null });
  assert.deepStrictEqual(unmodeled({ ...m("chip_7"), cooldown: -1 }).raison, "une fois par combat : hors régime");
  const t = turnType([m("chip_14")], lvl20, none);
  assert.deepStrictEqual(Object.values(t).map((x) => x.value), [0, 0, 0, 0]);
});

test("sac à dos : coût fixe de prise en main et usages bornés", () => {
  // Arme à prendre en main (1 PT) 3 PT/usage valeur 10, 2 usages max ; puce 4 PT valeur 12. 10 PT : arme ×2 (7) = 20 + rien,
  // ou arme ×1 (4) + puce (4) = 22.
  const counts = knapsack([
    { cost: 3, fixed: 1, max: 2, unit: 10, bonus: 0 },
    { cost: 4, fixed: 0, max: 1, unit: 12, bonus: 0 },
  ], 10);
  assert.deepStrictEqual(counts, [1, 1]);
});

// Puces de boost de force synthétiques (+10 à +70, 1 PT, 2 tours, recharge 3) et une puce de dégâts (60, 2 PT, chaque tour).
const boost = (n) => ({ key: `chip_9${n}`, kind: "chip", cost: 1, cooldown: 3, maxUses: 1, effects: [{ id: 38, value1: 10 * n, value2: 0, turns: 2, targets: 4 }] });
const hit = { key: "chip_900", kind: "chip", cost: 2, cooldown: 1, maxUses: 1, effects: [{ id: 1, value1: 60, value2: 0, turns: 0, targets: 1 }] };
const boosts = [1, 2, 3, 4, 5, 6, 7].map(boost);

test("plus de 5 objets de boost : les 5 dont le boost seul rapporte le plus, quel que soit l'ordre de port", () => {
  const s = { ...lvl20, agility: 0, tp: 20 };
  const forward = bestRegime([hit, ...boosts], s, none, "degats");
  const backward = bestRegime([...boosts].reverse().concat(hit), s, none, "degats");
  assert.deepStrictEqual(forward, backward);
  // +10 et +20 de force : hors calcul, nommés ; les 5 autres sont tenus actifs 2 tours sur 3.
  assert.deepStrictEqual(forward.boostsIgnores, ["chip_91", "chip_92"]);
  assert.ok(!("chip_91" in forward.uses) && forward.uses.chip_97 > 0);
});

test("sans cycle en MAX_TURNS tours : moyenne des tours simulés, plan non vide, signalée", () => {
  // Recharges 7, 9, 11 et 13 : l'état ne se répète qu'au bout de 9 009 tours.
  const chips = [7, 9, 11, 13].map((cd) => ({ ...hit, key: `chip_8${cd}`, cooldown: cd, cost: 1 }));
  const r = bestRegime(chips, { ...lvl20, strength: 0, agility: 0 }, none, "degats");
  assert.strictEqual(r.sansCycle, true);
  assert.deepStrictEqual(Object.keys(r.uses).sort(), ["chip_811", "chip_813", "chip_87", "chip_89"]);
  // 60 × (1/7 + 1/9 + 1/11 + 1/13) = 25,3 en moyenne, à l'arrondi des tours près.
  assert.ok(Math.abs(r.value - 25.3) < 0.3, String(r.value));
});
