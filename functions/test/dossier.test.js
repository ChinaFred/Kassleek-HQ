const test = require("node:test");
const assert = require("node:assert");
const { buildDossier, selectByFamily, gainsOf, allIn, capitalGains } = require("../lib/dossier.js");
const { capitalPrice } = require("../lib/capital.js");
const { replacementProblem } = require("../lib/gameRules.js");
const { parseCompat } = require("../lib/compat.js");
const catalog = require("./fixtures/catalog-items.json");
const table = parseCompat(require("./fixtures/compatibilite.json")).table;

// Poireautecteur au combat 55193168 : mitraillette, pistolet, bandage, roche, étincelle, caillou, casque, mur ; 15 capital libre.
const leek = (level, maxWeapons, maxChips) => ({
  level, capital: 15, maxWeapons, maxChips,
  stats: { life: 477, strength: 20, wisdom: 100, agility: 40, resistance: 0, science: 0, magic: 0, tp: 10 },
  baseStats: { life: 157, strength: 190, wisdom: 0, agility: 0, resistance: 0, science: 0, magic: 0, tp: 10 },
  weapons: [{ template: 38 }, { template: 37 }],
  chips: [3, 7, 18, 19, 21, 23].map((t) => ({ template: t })),
});
const input = (over) => ({
  leek: leek(20, 2, 7), catalog, compat: table, shields: { absolu: 10, relatif: 5 }, usage: null, habs: 3000,
  inventory: { weapons: [], chips: [{ template: 4, quantity: 1 }] }, ...over,
});

test("niveau 20, 3 000 habs : écartés comptés par raison, objet d'inventaire gratuit, ajout sur l'emplacement libre", () => {
  const d = buildDossier(input());
  // Même tour type que celui vérifié à la main (test/turnModel.test.js) : roche + étincelle + caillou = 49,9.
  assert.strictEqual(d.tourActuel.degats, 49.9);
  assert.deepStrictEqual(d.emplacementsLibres, { armes: 0, puces: 1 });
  assert.strictEqual(d.ecartes.texte,
    "10 objets écartés : 7 niveau trop haut, 2 trop chers pour les habs du compte, 1 sans gain au tour type");
  assert.strictEqual(d.candidats.length, 1);
  const [c] = d.candidats;
  assert.deepStrictEqual([c.id, c.nom, c.prix, c.obtention, c.famille], ["c1", "cure", 0, "inventaire", "soin"]);
  assert.deepStrictEqual(c.options.map((o) => [o.id, o.replaces, o.gains]),
    [["c1-1", 0, { soin: { avant: 51.6, apres: 94.1, delta: 42.5, pct: 82 } }]]);
  // Apport d'un objet porté : tour type sans lui contre avec lui.
  assert.deepStrictEqual(d.equipement.find((e) => e.cle === "chip_7").apport,
    { degats: { avant: 38.1, apres: 49.9, delta: 11.8, pct: 31 } });
});

test("niveau 120, emplacements pleins : remplacements, compatibilité partielle, objet non joué, effet non chiffré", () => {
  const d = buildDossier(input({ leek: leek(120, 2, 6), habs: 300000 }));
  assert.deepStrictEqual(d.emplacementsLibres, { armes: 0, puces: 0 });
  // Antidote : dans objetsExclus de la table → jamais lancé par l'IA.
  assert.strictEqual(d.ecartes.nonJoue, 1);
  assert.ok(!d.candidats.some((c) => c.nom === "antidote"));
  const worn = { weapon: [38, 37], chip: [3, 7, 18, 19, 21, 23] };
  for (const c of d.candidats) {
    assert.ok(c.options.length >= 1 && c.options.length <= 3);
    for (const o of c.options) assert.ok(worn[c.kind].includes(o.replaces), `${c.nom} remplace un objet porté`);
  }
  assert.deepStrictEqual(d.candidats.map((c) => c.id), d.candidats.map((_, i) => `c${i + 1}`));
  // Lance-flammes à la place de la mitraillette : 99,5 de dégâts par tour contre 49,9.
  const flame = d.candidats.find((c) => c.nom === "flame_thrower");
  assert.deepStrictEqual(flame.options[0].gains.degats, { avant: 49.9, apres: 99.5, delta: 49.6, pct: 99 });
  // Prisme : boosts de science et de magie non exploités par l'IA (table), nommés et hors du tour type.
  const prism = d.candidats.find((c) => c.nom === "prism");
  assert.strictEqual(prism.compatibilite, "partiel");
  assert.deepStrictEqual(prism.effetsNonExploites.map((e) => e.split(" : ")[0]), ["EFFECT_RAW_BUFF_SCIENCE", "EFFECT_RAW_BUFF_MAGIC"]);
  // Bottes de cuir (effet 31, PM) : gain non chiffré, jamais un zéro silencieux, placées après les candidats chiffrés.
  const boots = d.candidats.at(-1);
  assert.deepStrictEqual([boots.nom, boots.chiffre, boots.effetsNonChiffres], ["leather_boots", false, ["effet n°31"]]);
  // Tri par famille : dégâts, soin, bouclier relatif, puis le reste des dégâts par gain décroissant.
  assert.deepStrictEqual(d.candidats.map((c) => c.nom),
    ["flame_thrower", "cure", "prism", "venom", "protein", "motivation", "leather_boots"]);
});

test("garde du remplacement : une puce servie dans tous les combats n'est pas retirée pour un autre effet", () => {
  const all = (keys) => Object.fromEntries(keys.map((k) => [k, { partCombats: 100, parCombat: 1, partVictoires: 100, partDefaites: 100 }]));
  const usage = { combats: 12, objets: all(["chip_3", "chip_7", "chip_18", "chip_19", "chip_21", "chip_23"]) };
  const l = leek(120, 2, 6);
  const d = buildDossier(input({ leek: l, habs: 300000, usage }));
  assert.ok(d.ecartes.garde > 0);
  assert.ok(!d.candidats.some((c) => c.nom === "protein"));
  for (const c of d.candidats.filter((x) => x.kind === "chip")) {
    for (const o of c.options) {
      const r = `chip_${o.replaces}`;
      assert.strictEqual(replacementProblem({ key: r, name: r, info: catalog[r] }, { name: c.nom, info: catalog[`chip_${c.item}`] }, usage, l.stats), null);
    }
  }
});

test("sélection par famille : tour à tour dégâts, soin, boucliers, chacune par gain absolu décroissant", () => {
  const c = (nom, famille, delta) => ({ nom, famille, options: [{ gains: famille ? { [famille]: { avant: 10, apres: 10 + delta, delta, pct: null } } : {} }] });
  const list = [c("d1", "degats", 5), c("d2", "degats", 50), c("d3", "degats", 20), c("s1", "soin", 3), c("a1", "bouclierAbsolu", 1)];
  assert.deepStrictEqual(selectByFamily(list, 4).map((x) => x.nom), ["d2", "s1", "a1", "d3"]);
  // Écarts sous 0,05 : bruit d'arrondi, pas un gain.
  const tt = (v) => ({ degats: { value: v }, soin: { value: 0 }, bouclierAbsolu: { value: 0 }, bouclierRelatif: { value: 0 } });
  assert.deepStrictEqual(gainsOf(tt(10), tt(10.04)), {});
  assert.deepStrictEqual(gainsOf(tt(0), tt(12)), { degats: { avant: 0, apres: 12, delta: 12, pct: null } });
});

test("capital : coûts croissants (2 force par point sous 200, 1 au-delà), effet de chaque palier sur le tour type", () => {
  // Force 190 ajoutée, 15 capital : 5 points → 10 force jusqu'à 200, puis 10 → 10 force. Même prix que capitalPrice.
  assert.deepStrictEqual(allIn("strength", 190, 15), { cost: 15, gain: 20 });
  assert.deepStrictEqual(capitalPrice("strength", 190, 20), { cost: 15, gain: 20 });
  const d = buildDossier(input());
  const strength = d.capital.paliers.filter((p) => p.stat === "strength");
  assert.deepStrictEqual(strength.map((p) => [p.gain, p.cout, p.gains.degats.delta]), [[2, 1, 1.3], [20, 15, 12.9]]);
  assert.deepStrictEqual(d.capital.sansEffet, ["science", "magic"]);
  assert.deepStrictEqual(d.capital.inaccessibles, ["tp"]);
  // Le chiffrage d'un conseil de capital vérifié suit le même modèle que le dossier.
  assert.deepStrictEqual(capitalGains(input(), { strength: 20 }).degats, { avant: 49.9, apres: 62.8, delta: 12.9, pct: 26 });
});

test("note d'un changement : un premier bouclier ne rachète pas 40 % de dégâts perdus ; chiffres bruts inchangés", () => {
  const { scoreOf, familyOf, FIRST_EFFECT } = require("../lib/dossier.js");
  const swap = { degats: { avant: 100, apres: 60, delta: -40, pct: -40 }, bouclierAbsolu: { avant: 0, apres: 50, delta: 50, pct: null } };
  assert.ok(scoreOf(swap) < 0, String(scoreOf(swap)));
  assert.strictEqual(scoreOf({ bouclierAbsolu: swap.bouclierAbsolu }), FIRST_EFFECT);
  assert.strictEqual(familyOf({ bouclierAbsolu: swap.bouclierAbsolu }), "bouclierAbsolu");
  // +30 % de dégâts et un premier soin : famille des dégâts (gain relatif mesurable).
  assert.strictEqual(familyOf({ degats: { avant: 100, apres: 130, delta: 30, pct: 30 }, soin: { avant: 0, apres: 9, delta: 9, pct: null } }), "degats");
});

test("échéance : objets restants « non évalués (délai) », comptés et dits dans les limites", () => {
  let now = 0;
  const d = buildDossier(input({ leek: leek(120, 2, 6), habs: 300000, budgetMs: 3000, clock: () => (now += 1000) }));
  assert.ok(d.ecartes.nonEvalues > 0);
  assert.match(d.ecartes.texte, /non évalués \(délai\)/);
  assert.ok(d.limites.some((l) => l.startsWith("Temps de calcul dépassé (3 s)")));
  assert.strictEqual(buildDossier(input({ leek: leek(120, 2, 6), habs: 300000 })).ecartes.nonEvalues, 0);
});

test("plus de 5 boosts portés : apports jamais négatifs et identiques quel que soit l'ordre de port", () => {
  // Puces synthétiques : 7 boosts de force (+10 à +70, 1 PT, 2 tours, recharge 3) et une puce de dégâts (60, 2 PT).
  const cat = { chip_900: { kind: "chip", name: "frappe", level: 1, cost: 2, cooldown: 1, maxUses: 1, effects: [{ id: 1, value1: 60, value2: 0, turns: 0, targets: 1 }] } };
  for (let n = 1; n <= 7; n++) cat[`chip_9${n}`] = { kind: "chip", name: `force${n}`, level: 1, cost: 1, cooldown: 3, maxUses: 1, effects: [{ id: 38, value1: 10 * n, value2: 0, turns: 2, targets: 4 }] };
  const chips = [900, 91, 92, 93, 94, 95, 96, 97];
  const run = (order) => buildDossier({
    leek: { level: 10, capital: 0, maxWeapons: 0, maxChips: 8, stats: { life: 100, strength: 0, tp: 20 }, weapons: [], chips: order.map((t) => ({ template: t })) },
    catalog: cat, inventory: null, habs: 0, compat: null, shields: null, usage: null,
  });
  const a = run(chips);
  const b = run([...chips].reverse());
  const apports = (d) => Object.fromEntries(d.equipement.map((e) => [e.nom, e.apport]));
  assert.deepStrictEqual(apports(a), apports(b));
  assert.strictEqual(a.tourActuel.degats, b.tourActuel.degats);
  for (const e of a.equipement) for (const g of Object.values(e.apport)) assert.ok(g.delta > 0, `${e.nom} : ${g.delta}`);
  assert.ok(a.limites.some((l) => l.includes("force1, force2 hors du calcul")));
});
