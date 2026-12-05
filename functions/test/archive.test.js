const test = require("node:test");
const assert = require("node:assert");
const { historyIds, fightVersion, testFightsToCatchUp } = require("../lib/archive.js");

test("historique : identifiants sans doublon, du plus récent au plus ancien", () => {
  assert.deepStrictEqual(historyIds({ fights: [{ id: 5, date: 1 }, { id: 9 }, { id: 5 }, { id: "x" }] }), [9, 5]);
  assert.deepStrictEqual(historyIds([3, 7]), [7, 3]);
  assert.deepStrictEqual(historyIds(null), []);
});

test("version d'un combat : ligne du journal, sinon publication du compte, sinon null", () => {
  const pubs = [
    { account: "Kassbi", id: "aaaaaaa", commit: "aaaaaaa111", number: 1, subject: "s1", message: "x\nVersion: Un", published_at: 100 },
    { account: "Autre", id: "bbbbbbb", commit: "bbbbbbb222", number: 2, subject: "s2", message: "", published_at: 200 },
    { account: "Kassbi", id: "ccccccc", commit: "ccccccc333", number: 3, subject: "s3", message: "", published_at: 300 },
  ];
  const logs = { 98: { 1: [[1, 1, "Version : 3 (ccccccc) — trois"]] } };
  assert.strictEqual(fightVersion(logs, pubs, "Kassbi", 150).number, 3); // le journal l'emporte
  assert.deepStrictEqual(fightVersion(null, pubs, "Kassbi", 250), { commit: "aaaaaaa", number: 1, subject: "s1", version: "Un", publishedAt: 100, from: "publication" });
  assert.strictEqual(fightVersion({ 98: { 1: [[1, 1, "Version : locale"]] } }, pubs, "Inconnu", 250).number, 2);
  assert.strictEqual(fightVersion(null, pubs, "Kassbi", 50), null);
  // Version pas encore dans les publications : la ligne du journal fait foi (numéro, commit, titre).
  assert.deepStrictEqual(fightVersion({ 98: { 1: [[1, 1, "Version : 9 (38834d2) — Soin allié"]] } }, pubs, "Kassbi", 350),
    { commit: "38834d2", number: 9, subject: null, version: "Soin allié", publishedAt: null, from: "journal" });
  // Ancienne forme sans numéro.
  assert.strictEqual(fightVersion({ 98: { 1: [[1, 1, "Version : de569fe — Armes"]] } }, pubs, "Kassbi", 350).commit, "de569fe");
});

test("combats de test à rattraper : sans détail rangé, pas abandonnés, les plus récents d'abord", () => {
  const docs = [
    { id: "10", raw: "ok", farmerId: 1 },
    { id: "11", farmerId: 1 },
    { id: "12", raw: "sans-journal", rawFailures: 2, farmerId: 1 },
    { id: "13", raw: "sans-journal", rawFailures: 3, farmerId: 1 },
    { id: "14", farmerId: null },
    { id: "15", rawFailures: 1, farmerId: 2 },
  ];
  assert.deepStrictEqual(testFightsToCatchUp(docs).map((d) => d.id), ["15", "12", "11"]);
  assert.deepStrictEqual(testFightsToCatchUp(docs, 1).map((d) => d.id), ["15"]);
});
