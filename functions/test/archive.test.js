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
  assert.deepStrictEqual(fightVersion(null, pubs, "Kassbi", 250), { commit: "aaaaaaa", number: 1, build: 0, subject: "s1", version: "Un", publishedAt: 100, from: "publication" });
  assert.strictEqual(fightVersion({ 98: { 1: [[1, 1, "Version : locale"]] } }, pubs, "Inconnu", 250).number, 2);
  assert.strictEqual(fightVersion(null, pubs, "Kassbi", 50), null);
  // Version pas encore dans les publications : la ligne du journal fait foi (numéro, commit, titre).
  assert.deepStrictEqual(fightVersion({ 98: { 1: [[1, 1, "Version : 9 (38834d2) — Soin allié"]] } }, pubs, "Kassbi", 350),
    { commit: "38834d2", number: 9, build: 0, subject: null, version: "Soin allié", publishedAt: null, from: "journal" });
  // Build : « 46.1 » dans le journal ; une publication rangée (47 → 46.1) fait foi par son commit.
  assert.deepStrictEqual(fightVersion({ 98: { 1: [[1, 1, "Version : 46.1 (fa3187a) — Répliques"]] } }, [], "Kassbi", 0),
    { commit: "fa3187a", number: 46, build: 1, subject: null, version: "Répliques", publishedAt: null, from: "journal" });
  const renamed = [{ account: "Kassbi", id: "fa3187a", commit: "fa3187a9bc", number: 46, build: 1, former_number: 47, subject: "r", message: "", published_at: 400 }];
  const v = fightVersion({ 98: { 1: [[1, 1, "Version : 47 (fa3187a) — Répliques"]] } }, renamed, "Kassbi", 500);
  assert.strictEqual(v.number, 46);
  assert.strictEqual(v.build, 1);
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

test("historique : combat nouveau, journal à retenter, en attente ou abandonné", () => {
  const { historyStep } = require("../lib/archive.js");
  const now = 1_000_000;
  assert.strictEqual(historyStep({ hasFight: false }, 7, now), "new");
  // Détail rangé sans journal : nouvelle tentative, hors du plafond des combats nouveaux.
  assert.strictEqual(historyStep({ hasFight: true, logsFarmers: [8] }, 7, now), "retry");
  assert.strictEqual(historyStep({ hasFight: true, logsFarmers: [7] }, 7, now), "skip");
  // Détail ou journal refusé 3 fois : abandonné, nouveau ou non.
  assert.strictEqual(historyStep({ hasFight: false, failures: 3 }, 7, now), "skip");
  assert.strictEqual(historyStep({ hasFight: false, failures: 2 }, 7, now), "new");
  // Journal pas encore prêt : pas redemandé avant la date de prochaine tentative.
  assert.strictEqual(historyStep({ hasFight: true, retryAt: now + 1 }, 7, now), "wait");
  assert.strictEqual(historyStep({ hasFight: true, retryAt: now }, 7, now), "retry");
});

test("version d'un combat : une version lue dans un journal n'est jamais remplacée par une déduction", () => {
  const { replacesVersion } = require("../lib/archive.js");
  assert.strictEqual(replacesVersion("journal", { from: "publication" }), false);
  assert.strictEqual(replacesVersion("journal", null), false);
  assert.strictEqual(replacesVersion("journal", { from: "journal" }), true);
  assert.strictEqual(replacesVersion("publication", { from: "publication" }), true);
  assert.strictEqual(replacesVersion(undefined, null), true);
});

test("combats en attente : repli par la session seulement sur un refus 4xx hors 429, jamais sur un compte refusé", () => {
  const { retryWithSession, credentialsMarked } = require("../lib/fights.js");
  assert.strictEqual(retryWithSession("Leek Wars fight/get/1 : HTTP 409"), true);
  assert.strictEqual(retryWithSession("Leek Wars fight/get/1 : HTTP 404"), true);
  assert.strictEqual(retryWithSession("Leek Wars fight/get/1 : HTTP 429"), false);
  assert.strictEqual(retryWithSession("Leek Wars fight/get/1 : HTTP 503"), false);
  assert.strictEqual(retryWithSession("fetch failed"), false);
  assert.strictEqual(credentialsMarked({ credentialsRefusedAt: { seconds: 1 } }), true);
  assert.strictEqual(credentialsMarked({ credentialsRefused: true }), true);
  assert.strictEqual(credentialsMarked({ credentialsRefused: false }), false);
  assert.strictEqual(credentialsMarked({}), false);
});

test("combats en attente : more si tranche coupée, ou pleine avec au moins un combat sorti de l'attente", () => {
  const { pendingMore } = require("../lib/fights.js");
  // 30 combats lancés, tous encore en cours : l'app ne rappelle pas en boucle.
  assert.strictEqual(pendingMore(30, 30, 0), false);
  assert.strictEqual(pendingMore(30, 30, 1), true);
  // Tranche coupée par le délai.
  assert.strictEqual(pendingMore(12, 30, 0), true);
  assert.strictEqual(pendingMore(5, 5, 5), false);
});
