// Vérification des cibles des recommandations (J9) : capital, arme, puce.
const test = require("node:test");
const assert = require("node:assert/strict");
const { checkTarget } = require("../lib/targets.js");
const { effectText } = require("../lib/advice.js");

const catalog = {
  weapon_37: { kind: "weapon", name: "pistol", fr: "Pistolet", level: 1 },
  weapon_38: { kind: "weapon", name: "machine_gun", fr: "Mitraillette", level: 10 },
  weapon_45: { kind: "weapon", name: "laser", fr: "Laser", level: 80 },
  chip_1: { kind: "chip", name: "shock", fr: "Choc", level: 1 },
  chip_2: { kind: "chip", name: "spark", fr: "Étincelle", level: 6, buyable: true },
  chip_3: { kind: "chip", name: "trebuchet", fr: "Trébuchet", level: 6 },
};
// Niveau 20 : base de vie 157 ; 10 points de force déjà ajoutés.
const leek = {
  level: 20, capital: 12,
  baseStats: { life: 157, strength: 10, wisdom: 0, agility: 0, resistance: 0, science: 0, magic: 0, frequency: 100, tp: 10, mp: 3, cores: 1, ram: 6 },
  weapons: [{ template: 37 }], chips: [{ template: 1 }], maxWeapons: 1, maxChips: 2,
};
const inventory = { weapons: [{ template: 38, quantity: 1 }], chips: [] };
const check = (type, raw, l = leek) => checkTarget(type, raw, l, inventory, catalog);

test("capital : coût par paliers dans le capital libre", () => {
  const r = check("capital", { gains: [{ stat: "strength", gain: 10 }, { stat: "life", gain: 12 }], item: 0, replaces: 0 });
  assert.deepEqual(r.target, { type: "capital", gains: { strength: 10, life: 12 }, cost: 8, capital: 12 });
});

test("capital : coût au-delà du capital libre refusé", () => {
  const r = check("capital", { gains: [{ stat: "strength", gain: 30 }], item: 0, replaces: 0 });
  assert.match(r.error, /coût 15 capital, le poireau n'en a que 12/);
});

test("capital : gain hors palier refusé, jamais arrondi", () => {
  const r = check("capital", { gains: [{ stat: "strength", gain: 3 }], item: 0, replaces: 0 });
  assert.match(r.error, /\+3 strength n'existe pas sur le site : le palier donne \+4 pour 2 capital/);
});

test("capital : inconnu ou nul refusé", () => {
  const raw = { gains: [{ stat: "life", gain: 4 }], item: 0, replaces: 0 };
  assert.match(check("capital", raw, { ...leek, capital: null }).error, /capital libre inconnu/);
  assert.match(check("capital", raw, { ...leek, capital: 0 }).error, /aucun capital libre/);
});

test("capital : caractéristique inconnue ou en double refusée", () => {
  assert.match(check("capital", { gains: [{ stat: "luck", gain: 1 }] }).error, /inconnue/);
  assert.match(check("capital", { gains: [{ stat: "mp", gain: 1 }, { stat: "mp", gain: 1 }] }).error, /deux fois/);
});

test("arme : dans l'inventaire, remplace l'arme portée quand les emplacements sont pris", () => {
  const r = check("arme", { gains: [], item: 38, replaces: 37 });
  assert.equal(r.target.status, "inventaire");
  assert.equal(r.target.replacesName, "Pistolet");
  assert.match(check("arme", { gains: [], item: 38, replaces: 0 }).error, /les 1 emplacements sont pris/);
});

test("arme : niveau trop haut, déjà équipée, absente du catalogue", () => {
  assert.match(check("arme", { item: 45, replaces: 37 }).error, /Laser demande le niveau 80/);
  assert.match(check("arme", { item: 37, replaces: 0 }).error, /déjà équipée/);
  assert.match(check("arme", { item: 1, replaces: 37 }).error, /absente du catalogue/);
});

test("puce : emplacement libre, à acheter ; remplacement d'un objet non porté refusé", () => {
  const r = check("puce", { gains: [], item: 2, replaces: 0 });
  assert.equal(r.target.status, "a-acheter");
  assert.equal(r.target.replaces, null);
  assert.match(check("puce", { item: 2, replaces: 99 }).error, /n'est pas équipée/);
});

test("objet hors du marché et absent de l'inventaire refusé (objet spécial du jeu)", () => {
  assert.match(check("puce", { gains: [], item: 3, replaces: 0 }).error, /ni dans l'inventaire ni en vente au marché/);
});

test("effet : libellé officiel, bornes et durée", () => {
  const labels = { type_1: "Dégâts de <b>{0}</b> à <b>{1}</b>", type_13_fixed: "Empoisonne de <b>{0}</b>" };
  assert.equal(effectText({ id: 1, value1: 15, value2: 5, turns: 0 }, labels), "Dégâts de 15 à 20");
  assert.equal(effectText({ id: 13, value1: 8, value2: 0, turns: 3 }, labels), "Empoisonne de 8 pendant 3 tour(s)");
  assert.equal(effectText({ id: 99, value1: 1, value2: 1 }, labels), "effet n°99 : 1 à 2");
});
