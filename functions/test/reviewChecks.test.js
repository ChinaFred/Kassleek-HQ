const test = require("node:test");
const assert = require("node:assert");
const {
  dangerRows, fightChecks, fightStates, leekTurns, logTurns, moveChipsOf, patternCounts, unchosenCheck,
} = require("../lib/reviewChecks.js");
const { reduceLogs } = require("../lib/reviewData.js");

// Extraits réels (journal de l'IA : lignes de décision seulement, sans répliques ; combat : entités et actions de jeu) des combats
// des tickets #101 (55699325), #102 (55699323, tours 33 à 45) et #103 (55699324) de Leekwars-AIs, version 47.
const F = require("./fixtures/revue-101-102-103.json");
const MOVES = { teleport: new Set([78]), swap: new Set() };

test("#101 (55699325 T12) : le plan au sabre écarté est dans le faisceau et perd au total d'enchaînement", () => {
  const c = leekTurns(F["55699325"].logs).map(unchosenCheck).find((x) => x?.tour === 12);
  assert.strictEqual(c.verdict, "plan présent dans le faisceau, total inférieur au retenu");
  assert.strictEqual(c.totalEcarte, -1292.2);
  assert.strictEqual(c.totalRetenu, -1281.2);
  assert.strictEqual(c.letal, true);
  assert.strictEqual(c.chanceDeMort, 0.94);
  // Le piège du ticket : au score d'étape, l'écarté (-1233,9) passe devant le retenu (-1253,0) ; ce n'est pas ce qui décide.
  assert.ok(c.scoreEtapeEcarte > c.scoreEtapeRetenu);
  assert.match(c.motifJournal, /^lethal, death chance 0\.94/);
  // Ce que la revue reçoit (une ligne par plan écarté) et le compte des motifs du combat.
  const checks = fightChecks(F["55699325"].logs);
  assert.ok(checks.ecartes.some((l) => l.startsWith("T12 écarté [479>498 sword leap:jump@533>479 dmg 221.2 heal 26.5 danger 707.6 s -1233.9 lethal 0.94] mort 0.94 : " +
    "plan présent dans le faisceau, total inférieur au retenu (total écarté -1292.2, retenu -1281.2)")), checks.ecartes.join("\n"));
  assert.strictEqual(checks.motifs.ecartesLetauxScoreEtapeMeilleur, 1);
  assert.ok(checks.dangerParTour.includes("T11 c551 danger 693.1 perte prévue 212.5 -> subi 378"), checks.dangerParTour.join("\n"));
});

test("#101 : PV et cases rejoués du combat — Kassbi à 11 PV au tour 12, saut suivi jusqu'à la case 503", () => {
  const s = fightStates(F["55699325"].fight, "Kassbi", MOVES);
  assert.ok(s.includes("T12 : eux VanDamm 456/1054 c496 ; nous Kassbi 11/1391 c551"), s.join("\n"));
  assert.ok(s.some((l) => l.startsWith("T13 : ") && l.includes("nous Kassbi 11/1391 c503")));
  assert.ok(s.includes("mort au tour 17 : nous Kassbi"));
  assert.strictEqual(s.at(-1), "fin : eux VanDamm 30/1054 c416");
  // Sans la puce de saut, la case serait celle d'avant le saut (519) : les puces qui déplacent viennent du catalogue.
  assert.ok(fightStates(F["55699325"].fight, "Kassbi", { teleport: new Set(), swap: new Set() }).some((l) => l.startsWith("T13 : ") && l.includes("c519")));
  const moves = moveChipsOf({ templates: { chip: { 78: 144, 1: 2 } }, items: { chip_144: { effects: [{ id: 10 }, { id: 41 }] }, chip_2: { effects: [{ id: 1 }] } } });
  assert.deepStrictEqual([...moves.teleport], [78]);
});

test("#102 (55699323) : danger prévu 0 sur la case finale aux tours cités, et rien subi ensuite", () => {
  const rows = dangerRows(leekTurns(F["55699323"].logs));
  const at = (t) => rows.find((r) => r.tour === t);
  for (const t of [38, 39, 42, 43, 44]) {
    assert.deepStrictEqual([at(t).danger, at(t).subiEnsuite, at(t).ptUtilises], [0, 0, 0], `T${t}`);
  }
  // T35, autre tour à 0 PT : case exposée (270,3), perte prévue 160,3, subi 191 ensuite.
  assert.deepStrictEqual([at(35).danger, at(35).pertePrevue, at(35).subiEnsuite], [270.3, 160.3, 191]);
  const counts = patternCounts(leekTurns(F["55699323"].logs));
  assert.strictEqual(counts.tours, 13);
  assert.strictEqual(counts.tours0PT, 6);
});

test("#103 (55699324) : cases des bulbes autour de Kassbi en 578 (508 occupée aux tours 13 et 15, 561 au tour 14)", () => {
  const s = fightStates(F["55699324"].fight, "Kassbi", MOVES);
  const at = (t) => s.find((l) => l.startsWith(`T${t} : `));
  for (const t of [12, 13, 14, 15]) assert.match(at(t), /nous Kassbi \d+\/1391 c578/);
  assert.match(at(13), /puny_bulb#4 131\/131 c508/);
  assert.match(at(14), /puny_bulb#4 131\/131 c561/);
  assert.match(at(15), /puny_bulb#5 131\/131 c508/);
});

test("le journal transmis contient les lignes qui manquaient : faisceau et totaux, danger, prévision, cases, soins et boucliers adverses", () => {
  const r = reduceLogs(F["55699325"].logs, 20_000, [12]);
  const t12 = r.lines.filter((l) => l.startsWith("T12 "));
  const has = (re) => assert.ok(t12.some((l) => re.test(l)), `${re} absent :\n${t12.join("\n")}`);
  has(/^T12 \[Book\] beam -1292\.2: \[479>498 sword leap:jump@533>479 dmg 221\.2 heal 26\.5 danger 707\.6 s -1233\.9 lethal 0\.94\]/);
  has(/^T12 \[Book\] beam -1281\.2: \[503>503 /);
  has(/^T12 \[Book\] chosen: \[503>503 /);
  has(/^T12 \[Book\] danger by enemy at 503: VanDamm #1 leek 289\.4; danger 289\.4, exposed 289\.4, loss 11\.0$/);
  has(/^T12 \[Book\] turn-2 forecast of turn 11 at cell 583: predicted 887\.4, actual 797\.5, error -89\.9/);
  has(/^T12 \[Threat\] 52\/52 cells/);
  has(/^T12 \[Reachable\] me:52 \(6 MP\)/);
  has(/^T12 \[Book\] enemy heal per simulated turn: VanDamm #1/);
  has(/^T12 \[Book\] enemy shields by turn: VanDamm #1 82\/0 > 185\.2\/0 > 185\.2\/0/);
  assert.ok(r.toursDetailles.includes(12));
  // Budget serré : les tours prioritaires gardent leur détail (tour cité, fin du combat) et la coupure est annoncée.
  const tight = reduceLogs(F["55699325"].logs, 6_000, [12]);
  assert.ok(tight.toursDetailles.includes(12));
  assert.ok(tight.lines.join("\n").length <= 6_000);
  assert.match(tight.troncature, /^journal réduit à 6000 caractères : tours détaillés .*12/);
});

test("les tours des bulbes sont séparés de ceux du poireau", () => {
  const turns = logTurns(F["55699324"].logs);
  const t = turns.find((x) => x.turn === 13);
  assert.ok(t.bulb.length > 0 && t.bulb.every((l) => !/^\[History\]/.test(l)));
  assert.match(t.own[0], /TURN START/);
  const r = reduceLogs(F["55699324"].logs, 30_000, [13]);
  assert.ok(r.lines.some((l) => l.startsWith("T13 bulbes [Team] bulb #")));
});

test("ligne hostile de 100 000 chiffres : réduction et vérifications en quelques millisecondes", () => {
  const digits = "1".repeat(100_000);
  const lines = [digits, `[Book] beam ${digits}`, `[Book] chosen: [${digits}]`, `[Book] unchosen with more damage: [${digits}] reason: ${digits}`,
    `[Book] danger by enemy at 1: ${digits}`, `[Book] turn-2 forecast of turn 1 at cell 2: predicted ${digits}`, `=== ${digits}`,
    `[History] T1 TP 1/1 MP 1/1 dealt ${digits} taken ${digits}`, `-${digits}.${digits}`];
  const raw = { 0: { 1: lines.map((l) => [0, 1, l]) } };
  const t0 = performance.now();
  const red = reduceLogs(raw, 20_000, [1]);
  fightChecks(raw);
  patternCounts(leekTurns(raw));
  const ms = performance.now() - t0;
  assert.ok(ms < 200, `${ms} ms`);
  assert.ok(red.lines.every((l) => l.length <= 400));
});
