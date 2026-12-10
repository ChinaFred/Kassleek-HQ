const test = require("node:test");
const assert = require("node:assert");
const { parseCompat, classify } = require("../lib/compat.js");
const raw = require("./fixtures/compatibilite.json");
const catalog = require("./fixtures/catalog-items.json");

// Fixture : data/compatibilite.json du dépôt d'IA (schéma 1), tel qu'écrit par le dépôt d'IA en décembre 2026.
const table = parseCompat(raw).table;

test("table réelle lue : effets et objets exclus typés", () => {
  assert.ok(table);
  assert.strictEqual(table.objetsExclus.length, 29);
  assert.strictEqual(table.ignorees, 0);
  assert.strictEqual(table.effets.find((e) => e.id === 2).niveau, "partiel");
});

test("schéma inconnu, contenu illisible, entrée mal formée écartée et comptée", () => {
  assert.deepStrictEqual(parseCompat({ ...raw, schema: 2 }), { etat: "schema-inconnu", detail: "schéma 2 (1 attendu)" });
  assert.strictEqual(parseCompat("texte").etat, "illisible");
  assert.strictEqual(parseCompat({ schema: 1, effets: {} , objetsExclus: [] }).etat, "illisible");
  const p = parseCompat({ schema: 1, effets: [{ id: 1, niveau: "joue" }, { id: "x", niveau: "joue" }, { id: 3, niveau: "peut-être" }],
    objetsExclus: [{ type: "bouclier", id: 1 }] });
  assert.strictEqual(p.table.effets.length, 1);
  assert.strictEqual(p.table.ignorees, 3);
});

test("classement d'un objet : joué, partiel, non joué, inconnu", () => {
  const c = (key) => classify(catalog[key].kind, Number(key.split("_")[1]), catalog[key].effects, table);
  // Roche : dégâts seuls, exploités.
  assert.deepStrictEqual(c("chip_7"), { etat: "joue", exploite: [true], nonExploites: [], raison: null });
  // Fusil d'explorateur (arme : identifiant `item` 175) : dans objetsExclus.
  assert.strictEqual(c("weapon_175").etat, "non-joue");
  // Antidote : son soin est dans nonExploiteSur de EFFECT_HEAL, mais l'objet entier est exclu : non joué d'abord.
  assert.strictEqual(c("chip_110").etat, "non-joue");
  // Prisme : boosts de force, sagesse, agilité, résistance exploités ; science et magie brutes ignorées → partiel.
  const prism = c("chip_276");
  assert.strictEqual(prism.etat, "partiel");
  assert.deepStrictEqual(prism.exploite, [true, true, true, true, false, false]);
  assert.deepStrictEqual(prism.nonExploites.map((e) => e.nom), ["EFFECT_RAW_BUFF_SCIENCE", "EFFECT_RAW_BUFF_MAGIC"]);
  // Laser B : soin rendu à la cible d'une arme de dégâts, exploité (compté contre nous par l'IA).
  assert.strictEqual(c("weapon_60").etat, "joue");
  // Effet absent de la table, ou table absente : compatibilité inconnue, effets gardés faute de savoir.
  assert.deepStrictEqual(classify("chip", 9999, [{ id: 999 }], table),
    { etat: "inconnue", exploite: [true], nonExploites: [], raison: "un effet de l'objet manque à la table" });
  assert.strictEqual(classify("chip", 7, [{ id: 1 }], null).etat, "inconnue");
});

test("garde du cache : 1 h pour une table lue, 5 min absente ou en erreur (l'éleveur peut l'ajouter ou la corriger)", () => {
  const { compatTtl } = require("../lib/compat.js");
  assert.strictEqual(compatTtl("lue"), 3600 * 1000);
  for (const etat of ["absente", "illisible", "schema-inconnu"]) assert.strictEqual(compatTtl(etat), 5 * 60 * 1000, etat);
});
