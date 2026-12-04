// Coût du capital (J9) : mêmes cas que test/capital_test.dart (table du front officiel, src/model/costs.ts).
const test = require("node:test");
const assert = require("node:assert/strict");
const { capitalPrice } = require("../lib/capital.js");

const price = (s, added, q) => {
  const p = capitalPrice(s, added, q);
  return [p.cost, p.gain];
};

test("force : +2 par point de capital sous 200", () => {
  assert.deepEqual(price("strength", 0, 1), [1, 2]);
  assert.deepEqual(price("strength", 0, 10), [5, 10]);
  assert.deepEqual(price("strength", 0, 100), [50, 100]);
});

test("force : le palier change en cours d'ajout", () => {
  assert.deepEqual(price("strength", 195, 10), [7, 10]);
  assert.deepEqual(price("strength", 400, 1), [2, 1]);
});

test("PT : coût croissant de 30 à 75 pour 10 points", () => {
  assert.deepEqual(price("tp", 0, 1), [30, 1]);
  assert.deepEqual(price("tp", 0, 10), [525, 10]);
});

test("vie : +4 par capital sous 1000", () => {
  assert.deepEqual(price("life", 834, 10), [3, 12]);
});
