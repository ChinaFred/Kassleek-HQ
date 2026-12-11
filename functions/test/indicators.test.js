// Indicateurs de combat (J8) : calcul sur un combat réel et sur des actions construites à la main.
// Lancé par `npm test` (compile puis exécute avec node --test).
const test = require("node:test");
const assert = require("node:assert/strict");
const { indicatorsOf, costOfCatalog, aggregate, lacksShields, withShields } = require("../lib/indicators.js");
const { daysToMark } = require("../lib/statsDays.js");
const fight = require("./fixtures/fight-55193168.json");

const costOf = costOfCatalog(fight.catalog);

test("combat 55193168 : Poireautecteur gagne au tour 48", () => {
  const i = indicatorsOf(fight, ["Poireautecteur"], costOf);
  assert.equal(i.version, 1);
  assert.equal(i.turns, 48);
  assert.equal(i.turnLimit, false);
  assert.equal(i.enemyLifePct, 0);
  const l = i.leeks[0];
  assert.deepEqual(
    { dmgOut: l.dmgOut, dmgIn: l.dmgIn, healIn: l.healIn, life: l.life, lifeMax: l.lifeMax, deathTurn: l.deathTurn, turns: l.turns },
    { dmgOut: 1994, dmgIn: 1755, healIn: 1628, life: 350, lifeMax: 477, deathTurn: null, turns: 48 },
  );
  assert.deepEqual({ tpAvg: l.tpAvg, tpMax: l.tpMax, tpUnder: l.tpUnder }, { tpAvg: 9.6, tpMax: 10, tpUnder: 3 });
  assert.equal(l.uses.weapon_38, 28); // mitraillette : template 2, objet 38
  assert.ok(JSON.stringify(i).length < 1024);
});

test("combat 55193168 vu d'Elmex : mort au tour 48, 36 tours sur 47 sous 10 PT", () => {
  const l = indicatorsOf(fight, ["Elmex"], costOf).leeks[0];
  assert.deepEqual(
    { dmgOut: l.dmgOut, dmgIn: l.dmgIn, deathTurn: l.deathTurn, turns: l.turns, tpAvg: l.tpAvg, tpUnder: l.tpUnder },
    { dmgOut: 1755, dmgIn: 1994, deathTurn: 48, turns: 47, tpAvg: 7.5, tpUnder: 36 },
  );
});

test("combat 55193168 : un coup entièrement absorbé par le bouclier absolu est émis (perte de 0 PV) et compté", () => {
  // Caillou et étincelle contre le casque d'Elmex (21 absolu) : 12 actions « PV perdus » de valeur 0, toutes sous bouclier.
  const zero = fight.data.actions.filter((a) => a[0] === 101 && a[1] === 0 && a[2] === 0);
  assert.equal(zero.length, 12);
  const l = indicatorsOf(fight, ["Poireautecteur"], costOf).leeks[0];
  assert.deepEqual([l.hitsOut, l.enemyAbsShield, l.enemyRelShield], [142, 8.3, 4.6]);
});

test("indicateurs rangés avant les boucliers adverses : seuls ces champs complétés, aucun jour des statistiques marqué", () => {
  const fresh = indicatorsOf(fight, ["Poireautecteur"], costOf);
  const { hitsOut, hitsIn, enemyAbsShield, enemyRelShield, ...old } = fresh.leeks[0];
  // Valeur rangée différente du recalcul : elle est gardée (seuls les quatre champs manquants sont pris dans le recalcul).
  const stored = { ...fresh, leeks: [{ ...old, dmgOut: 1 }] };
  assert.equal(lacksShields(stored), true);
  const next = withShields(stored, fresh);
  assert.equal(lacksShields(next), false);
  assert.deepEqual(next, { ...stored, leeks: [{ ...old, dmgOut: 1, hitsOut, hitsIn, enemyAbsShield, enemyRelShield }] });
  assert.deepEqual([next.leeks[0].hitsOut, next.leeks[0].enemyAbsShield, next.leeks[0].enemyRelShield], [142, 8.3, 4.6]);
  // Détail non rangé : inconnus (null), plus à compléter.
  const unknown = withShields(stored, null);
  assert.deepEqual(unknown.leeks[0], { ...old, dmgOut: 1, hitsOut: null, hitsIn: null, enemyAbsShield: null, enemyRelShield: null });
  assert.equal(lacksShields(unknown), false);
  // Poireau déjà complet : inchangé.
  assert.equal(withShields(next, null).leeks[0], next.leeks[0]);
  assert.equal(lacksShields(fresh), false);
  // Réécriture du combat : la vue utile aux statistiques ne change pas.
  const doc = { id: 55193168, date: 1765400000, type: 0, context: 2, status: "done", ownerUid: "u", result: "win" };
  assert.deepEqual(daysToMark({ ...doc, indicators: stored }, { ...doc, indicators: next }), []);
  assert.deepEqual(daysToMark({ ...doc, indicators: stored }, { ...doc, indicators: unknown }), []);
});

test("coût inconnu : PT absents, usage gardé sous le template", () => {
  const l = indicatorsOf(fight, ["Poireautecteur"], () => null).leeks[0];
  assert.equal(l.tpAvg, null);
  assert.equal(l.tpUnder, null);
  assert.equal(l.uses.weapon_t2, 28);
});

test("poireau absent : null", () => {
  assert.equal(indicatorsOf(fight, ["Inconnu"], costOf), null);
});

// Combat construit : notre poireau 0 et son bulbe 2 contre 1 ; poison de 0 sur 1 ; limite de tours.
const built = {
  report: { duration: 2 },
  data: {
    leeks: [
      { id: 0, name: "Nous", team: 1, life: 100, tp: 10, summon: false },
      { id: 1, name: "Eux", team: 2, life: 200, tp: 10, summon: false },
      { id: 2, name: "bulbe", team: 1, life: 50, summon: true, owner: 0 },
    ],
    actions: [
      [6, 1],
      [7, 0], [302, 5, 7, 0, 1, 13, 20, 2], [8, 0, 10, 3],
      [7, 2], [101, 1, 30, 0], [8, 2, 4, 0],
      [7, 1], [110, 1, 20], [101, 0, 40, 0], [108, 1, 5], [8, 1, 10, 3],
      [6, 2],
    ],
  },
};

test("bulbe rattaché à l'invocateur, poison au lanceur, limite de tours", () => {
  const i = indicatorsOf(built, ["Nous"], () => ({ key: "x", cost: 1 }));
  const l = i.leeks[0];
  assert.equal(l.dmgOut, 30 + 20 + 5); // bulbe + poison + renvoi
  assert.equal(l.dmgIn, 40);
  assert.equal(i.turnLimit, true);
  assert.equal(i.enemyLifePct, Math.round((100 * (200 - 55)) / 200));
  assert.equal(i.leeks.length, 1); // le bulbe n'a pas de ligne
});

test("agrégat : échantillons, médianes, combats sans détail", () => {
  const ind = (dmgOut, tpAvg) => ({ version: 1, turns: 10, turnLimit: false, enemyLifePct: 40,
    leeks: [{ name: "Nous", dmgOut, dmgIn: 0, healIn: 0, life: 50, lifeMax: 100, deathTurn: null, turns: 10, tpAvg, tpMax: 10, tpUnder: 5, mpAvg: 1, uses: {} }] });
  const a = aggregate([
    { result: "loss", indicators: ind(100, 8) },
    { result: "loss", indicators: ind(300, null) },
    { result: "loss", indicators: ind(200, 6) },
    { result: "win", indicators: null },
    { result: "draw", indicators: ind(1, 1) },
    { result: null, indicators: ind(7, 7) }, // camp non identifié : ni nul, ni victoire, ni défaite
  ], "Nous");
  assert.deepEqual(
    { total: a.total, win: a.win, draw: a.draw, loss: a.loss, unknown: a.unknown, noDetail: a.noDetail },
    { total: 6, win: 1, draw: 1, loss: 3, unknown: 1, noDetail: 1 },
  );
  assert.equal(a.losses.n, 3);
  assert.deepEqual(a.losses.metrics.dmgOut, { n: 3, median: 200, mean: 200 });
  assert.deepEqual(a.losses.metrics.tpAvg, { n: 2, median: 7, mean: 7 });
  assert.equal(a.wins.n, 0);
  assert.equal(a.draws.n, 1); // le nul a ses propres médianes
  assert.deepEqual(a.draws.metrics.dmgOut, { n: 1, median: 1, mean: 1 });
  assert.deepEqual(a.wins.metrics.dmgOut, { n: 0, median: null, mean: null });
});
