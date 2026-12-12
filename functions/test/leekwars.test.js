// Attente avant de rejouer une requête refusée par Leek Wars pour débit (429, `retry_after` en secondes).
const test = require("node:test");
const assert = require("node:assert/strict");
const { rateWait } = require("../lib/leekwars.js");

test("attente après un 429 : retry_after doublé à chaque essai, 8 s au plus", () => {
  assert.equal(rateWait(1, 1), 1250);
  assert.equal(rateWait(2, 1), 2250);
  assert.equal(rateWait(3, 1), 4250);
  assert.equal(rateWait(3, 5), 8250);
  assert.equal(rateWait(1, undefined), 1250);
});
