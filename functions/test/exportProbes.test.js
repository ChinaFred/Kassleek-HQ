const test = require("node:test");
const assert = require("node:assert");
const { probeExport } = require("../lib/exportFights");

test("probeExport : champs de résultat seulement, dates en millisecondes, rien d'autre ne sort", () => {
  const ts = (ms) => ({ toMillis: () => ms });
  const out = probeExport("abc", {
    ownerUid: "u", mode: "controle", leekName: "GrosPoivreau", status: "terminee", error: null, sha7: "fb9d744",
    execution: "projects/p/locations/r/jobs/j/executions/e", commit: "f".repeat(40), combatSource: 5, chercherDepuis: ts(1),
    createdAt: ts(1000), launchedAt: ts(2000), endedAt: ts(3000), mesures: { rendus: 40 }, controle: { paires: {} },
    variante: { nom: "offensif" }, combats: [{ cle: "t0-c0" }], plan: [{ cle: "t0-c0", variante: "temoin" }],
  });
  assert.deepStrictEqual(Object.keys(out).sort(), ["archives", "builds", "combats", "commit", "config", "controle", "createdAt", "delaiMs", "endedAt", "error", "graines", "id", "launchedAt", "leekId", "leekName", "mesures", "mode", "plafonds", "plan", "repo", "sha7", "status", "taches", "tournoi", "variante", "variantes", "version"]);
  // Tournoi : plan et combats compacts sortent décodés ; un JSON abîmé sort null.
  const t = probeExport("t", { planJson: '[["t0-c0",0,1,2,0]]', combatsJson: "{" });
  assert.deepStrictEqual(t.planTournoi, [["t0-c0", 0, 1, 2, 0]]);
  assert.strictEqual(t.combatsTournoi, null);
  assert.deepStrictEqual([out.id, out.createdAt, out.launchedAt, out.endedAt, out.mode, out.leekId], ["abc", 1000, 2000, 3000, "controle", null]);
  assert.strictEqual(probeExport("x", {}).createdAt, null);
});
