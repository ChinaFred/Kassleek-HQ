const test = require("node:test");
const assert = require("node:assert");
const { checkStatsInput, cleanConstats, STATS_MAX_INPUT } = require("../lib/statsInsights.js");

const ok = { scope: "Kassbi", filtres: { type: "solo", periode: "30 jours" }, series: { combats: 42 } };

test("entrée : résumé accepté, filtres et périmètre rendus", () => {
  const r = checkStatsInput(ok);
  assert.strictEqual(r.ok, true);
  assert.deepStrictEqual(r.filters, { type: "solo", periode: "30 jours" });
  assert.strictEqual(r.input, '{"combats":42}');
});

test("entrée : périmètre, filtres, ancien format et taille refusés", () => {
  assert.strictEqual(checkStatsInput({ ...ok, scope: "" }).ok, false);
  assert.strictEqual(checkStatsInput({ ...ok, scope: "x".repeat(101) }).ok, false);
  assert.strictEqual(checkStatsInput({ ...ok, filtres: { type: "battle royale", periode: "tout" } }).ok, false);
  assert.strictEqual(checkStatsInput({ ...ok, filtres: { type: "solo", periode: "hier" } }).ok, false);
  assert.strictEqual(checkStatsInput({ ...ok, series: [1] }).ok, false);
  const old = checkStatsInput({ scope: "Kassbi", tables: { Poireau: [] } });
  assert.match(old.error, /Mets l'app à jour/);
  const big = checkStatsInput({ ...ok, series: { x: "a".repeat(STATS_MAX_INPUT) } });
  assert.strictEqual(big.ok, false);
  assert.match(big.error, /trop gros/);
});

test("constats : 3 au plus, textes vides écartés, valeurs inconnues ramenées", () => {
  const c = (texte, extra = {}) => ({ texte, chiffre: "-6 pts", confiance: "forte", action: "Revois la v42.", cible: "versions", ...extra });
  const out = cleanConstats({ constats: [c(""), c("A", { confiance: "certaine", cible: "profil" }), c("B"), c("C"), c("D")] });
  assert.deepStrictEqual(out.map((x) => x.texte), ["A", "B", "C"]);
  assert.strictEqual(out[0].confiance, "indice");
  assert.strictEqual(out[0].cible, "aucune");
  assert.strictEqual(out[1].confiance, "forte");
  assert.deepStrictEqual(cleanConstats(null), []);
  assert.deepStrictEqual(cleanConstats({ constats: "x" }), []);
});
