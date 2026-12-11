/*
 * Refus de Leek Wars au lancement d'un combat (`src/fights.ts`, `src/session.ts`) : `garden/start-*-fight` répond le code
 * en chaîne JSON nue avec un statut 409 (relevé le 11 déc. 2026 : `"error_fight_target_not_in_garden"`).
 */
const test = require("node:test");
const assert = require("node:assert");
const { LwError, lwErrorCode } = require("../lib/session.js");
const { toHttps, stillGenerating, targetGone } = require("../lib/fights.js");

test("code d'erreur : chaîne nue, objet {error}, sinon statut HTTP", () => {
  assert.strictEqual(lwErrorCode(409, "error_fight_target_not_in_garden"), "error_fight_target_not_in_garden");
  assert.strictEqual(lwErrorCode(400, { error: "not_enough_fights" }), "not_enough_fights");
  assert.strictEqual(lwErrorCode(409, null), "HTTP 409");
  assert.strictEqual(lwErrorCode(502, ""), "HTTP 502");
});

test("refus traduit quel que soit le préfixe du code, code brut sinon", () => {
  assert.match(toHttps(new LwError(409, "error_fight_target_not_in_garden")).message, /plus dans le potager/);
  assert.match(toHttps(new LwError(409, "not_enough_fights")).message, /Plus de combats/);
  assert.strictEqual(toHttps(new LwError(409, "error_fight_xyz")).message, "Leek Wars refuse : error_fight_xyz");
});

test("combat en génération : refus passager, les autres arrêtent le lot", () => {
  assert.strictEqual(stillGenerating(new LwError(409, "error_fight_already_has_fight_in_generation")), true);
  assert.strictEqual(stillGenerating(new LwError(409, "error_fight_not_enough_fights")), false);
  assert.strictEqual(stillGenerating(new Error("x")), false);
});

test("adversaire proposé puis refusé : un autre adversaire est tiré, pas pour les autres refus", () => {
  assert.strictEqual(targetGone(new LwError(409, "error_fight_target_not_in_garden")), true);
  assert.strictEqual(targetGone(new LwError(409, "error_fight_not_enough_fights")), false);
});
