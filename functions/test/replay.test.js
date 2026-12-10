/*
 * Rejeu en défi (`src/replay.ts`) : poireau, adversaire, seed et côté déduits d'un combat réel (`fixtures/fight-55193168.json`,
 * `fight/get` : notre poireau Poireautecteur, id 136559, est dans le camp 2 ; seed 1817477326).
 */
const test = require("node:test");
const assert = require("node:assert");
const { replayPlan, challengeRefusal } = require("../lib/replay.js");
const fight = require("./fixtures/fight-55193168.json");

const us = [{ id: 136559 }];

test("rejeu : notre poireau, l'adversaire, la seed et notre côté (camp 2 : right)", () => {
  assert.deepStrictEqual(replayPlan(fight, us), { leekId: 136559, targetId: 136594, seed: 1817477326, side: "right" });
  // Vu de l'autre camp : côté gauche.
  assert.deepStrictEqual(replayPlan(fight, [{ id: 136594 }]), { leekId: 136594, targetId: 136559, seed: 1817477326, side: "left" });
});

test("rejeu : refusé hors solo, en test, sans seed ou sans nos poireaux", () => {
  assert.strictEqual(replayPlan({ ...fight, type: 1 }, us).reason, "not-solo");
  assert.strictEqual(replayPlan({ ...fight, context: 0 }, us).reason, "not-solo");
  assert.strictEqual(replayPlan({ ...fight, leeks1: [{ id: -3 }] }, us).reason, "not-solo"); // robot
  assert.strictEqual(replayPlan({ ...fight, seed: undefined }, us).reason, "no-seed");
  assert.strictEqual(replayPlan({ ...fight, seed: 0 }, us).reason, "no-seed");
  assert.strictEqual(replayPlan(fight, [{ id: 1 }]).reason, "not-ours");
  assert.strictEqual(replayPlan(fight, undefined).reason, "not-ours");
});

test("rejeu : refus de Leek Wars traduits, avec ou sans préfixe error_fight_", () => {
  assert.strictEqual(challengeRefusal("error_fight_not_enough_challenges").reason, "no-challenges");
  assert.strictEqual(challengeRefusal("not_enought_challenges").reason, "no-challenges");
  assert.strictEqual(challengeRefusal("error_fight_opponent_is_your_account").reason, "own-opponent");
  assert.strictEqual(challengeRefusal("autre_chose").reason, "leekwars");
});

test("rejeu : place du plafond rendue seulement sur refus certain (identifiants, 4xx), jamais sur issue incertaine", () => {
  const { surelyNotLaunched } = require("../lib/replay.js");
  const { LwError, NoCredentials, CredentialsRefused } = require("../lib/session.js");
  const { HttpsError } = require("firebase-functions/v2/https");
  assert.strictEqual(surelyNotLaunched(new NoCredentials("x")), true);
  assert.strictEqual(surelyNotLaunched(new CredentialsRefused("x")), true);
  assert.strictEqual(surelyNotLaunched(new LwError(400, "not_enough_challenges")), true);
  assert.strictEqual(surelyNotLaunched(new LwError(429, "HTTP 429")), true);
  // Panne de Leek Wars, délai dépassé ou réseau coupé (`lwSend`), réponse inattendue : le défi a peut-être été créé.
  assert.strictEqual(surelyNotLaunched(new LwError(502, "HTTP 502")), false);
  assert.strictEqual(surelyNotLaunched(new Error("Leek Wars ne répond pas (garden/start-solo-challenge) : réessaie plus tard.")), false);
  assert.strictEqual(surelyNotLaunched(new HttpsError("internal", "Réponse inattendue de Leek Wars au lancement du défi.")), false);
});
