const { test } = require("node:test");
const assert = require("node:assert");
const { HttpsError } = require("firebase-functions/v2/https");
const { parseTicketBody, tokenMatches, statusOf } = require("../lib/ticketDeploy.js");

const SHA = "0123456789abcdef0123456789abcdef01234567";

test("ticketDeploy : corps validé strictement (commit de 40 caractères, 1 à 50 tickets distincts, rien d'autre)", () => {
  assert.deepStrictEqual(parseTicketBody({ commit: SHA, tickets: [12, 3] }), { commit: SHA, tickets: [3, 12] });
  for (const bad of [
    null, [], "x", { commit: SHA }, { commit: SHA, tickets: [1], supprimer: true }, { commit: SHA.slice(0, 7), tickets: [1] },
    { commit: SHA.toUpperCase(), tickets: [1] }, { commit: SHA, tickets: [] }, { commit: SHA, tickets: [1, 1] }, { commit: SHA, tickets: ["1"] },
    { commit: SHA, tickets: [0] }, { commit: SHA, tickets: Array.from({ length: 51 }, (_, i) => i + 1) },
  ]) {
    assert.strictEqual(parseTicketBody(bad), null, JSON.stringify(bad));
  }
});

test("ticketDeploy : jeton comparé en entier, refusé s'il est court ou absent", () => {
  const token = "t".repeat(64);
  assert.strictEqual(tokenMatches(`Bearer ${token}`, token), true);
  assert.strictEqual(tokenMatches(`Bearer ${token}x`, token), false);
  assert.strictEqual(tokenMatches(token, token), false);
  assert.strictEqual(tokenMatches(undefined, token), false);
  assert.strictEqual(tokenMatches("Bearer court", "court"), false);
});

test("ticketDeploy : code HTTP d'après la raison du refus", () => {
  const err = (raison) => new HttpsError("failed-precondition", "m", { raison });
  assert.strictEqual(statusOf(err("verrou")), 409);
  assert.strictEqual(statusOf(err("plafond")), 429);
  for (const r of ["commit", "controles", "controles_en_cours"]) assert.strictEqual(statusOf(err(r)), 422);
  assert.strictEqual(statusOf(new HttpsError("unavailable", "GitHub")), null);
  // Plafond des tentatives (`quota`, sans raison) : 429.
  assert.strictEqual(statusOf(new HttpsError("resource-exhausted", "Plafond")), 429);
  assert.strictEqual(statusOf(new Error("x")), null);
});
