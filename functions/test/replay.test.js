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
