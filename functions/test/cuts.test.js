const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const { classifyCut, reloadTurn, cutCounts } = require("../lib/cuts.js");
const { fightReport } = require("../lib/fightReport.js");

const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/cut-classification.json"), "utf8"));

for (const c of fixture.lignes) {
  test(`classification : ${c.cas}`, () => {
    assert.strictEqual(classifyCut(c.ligne), c.attendu);
    if (c.tour != null) assert.strictEqual(reloadTurn(c.ligne), c.tour);
  });
}

test(`rapport : ${fixture.combat.cas}`, () => {
  const c = fixture.combat;
  const r = fightReport(c.fight, c.logs, c.names, c.texts, c.entityNames);
  assert.deepStrictEqual(r.searchCuts, c.attendu.searchCuts);
  assert.deepStrictEqual(r.gameCuts, c.attendu.gameCuts);
  assert.deepStrictEqual(cutCounts(r), c.attendu.comptes);
  assert.deepStrictEqual(cutCounts(r, "Kassbi"), c.attendu.comptes);
  assert.deepStrictEqual(cutCounts(r, "Adversaire"), { ecourtees: 0, jeu: 0, nonDistinguees: 0 });
});
