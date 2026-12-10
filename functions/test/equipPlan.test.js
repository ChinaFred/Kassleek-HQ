// Résolution d'un équipement par identifiants de modèle (cible de recommandation) en actions Leek Wars.
const test = require("node:test");
const assert = require("node:assert/strict");
const { planEquip } = require("../lib/equipPlan.js");

const catalog = {
  weapon_37: { kind: "weapon", name: "pistol", fr: "Pistolet", level: 1 },
  weapon_38: { kind: "weapon", name: "machine_gun", fr: "Mitraillette", level: 10 },
  weapon_45: { kind: "weapon", name: "laser", fr: "Laser", level: 80 },
  chip_1: { kind: "chip", name: "shock", fr: "Choc", level: 1 },
  chip_2: { kind: "chip", name: "spark", fr: "Étincelle", level: 6 },
  chip_3: { kind: "chip", name: "trebuchet", fr: "Trébuchet", level: 6 },
};
const leek = {
  level: 20,
  weapons: [{ id: 901, template: 37 }], maxWeapons: 1,
  chips: [{ id: 801, template: 1 }], maxChips: 2,
};
const inventory = {
  weapons: [{ id: 501, template: 38, quantity: 1 }, { id: 502, template: 45, quantity: 1 }],
  chips: [{ id: 601, template: 2, quantity: 1 }, { id: 602, template: 3, quantity: 0 }],
};

test("objet en inventaire et emplacement libre : ajout seul, rien à retirer", () => {
  assert.deepEqual(planEquip("chip", 2, null, leek, inventory, catalog), {
    status: "do", add: { pileId: 601, template: 2, name: "Étincelle" }, remove: null,
  });
});

test("emplacement libre : replaces donné n'est pas retiré", () => {
  const r = planEquip("chip", 2, 1, leek, inventory, catalog);
  assert.equal(r.remove, null);
});

test("emplacements pleins avec replaces porté : retrait de l'objet porté puis ajout", () => {
  assert.deepEqual(planEquip("weapon", 38, 37, leek, inventory, catalog), {
    status: "do",
    add: { pileId: 501, template: 38, name: "Mitraillette" },
    remove: { id: 901, template: 37, name: "Pistolet" },
  });
});

test("emplacements pleins sans replaces : il faut choisir l'objet à retirer", () => {
  const r = planEquip("weapon", 38, null, leek, inventory, catalog);
  assert.equal(r.status, "error");
  assert.equal(r.reason, "choose-replacement");
});

test("emplacements pleins avec replaces non porté : il faut choisir l'objet à retirer", () => {
  const r = planEquip("weapon", 38, 45, leek, inventory, catalog);
  assert.equal(r.reason, "choose-replacement");
  assert.match(r.message, /Laser n'est pas équipé/);
});

test("objet déjà porté : réponse dédiée, pas une erreur", () => {
  assert.deepEqual(planEquip("weapon", 37, null, leek, inventory, catalog), { status: "already", name: "Pistolet" });
});

test("objet absent de l'inventaire (ou pile vide) : refus not-in-inventory", () => {
  assert.equal(planEquip("chip", 3, null, leek, inventory, catalog).reason, "not-in-inventory");
  assert.equal(planEquip("chip", 2, null, leek, null, catalog).reason, "not-in-inventory");
});

test("niveau insuffisant : refus level-too-low", () => {
  const r = planEquip("weapon", 45, 37, leek, inventory, catalog);
  assert.equal(r.reason, "level-too-low");
  assert.match(r.message, /niveau 80/);
});
