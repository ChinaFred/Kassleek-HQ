const { test } = require("node:test");
const assert = require("node:assert");
const { findItem } = require("../lib/market.js");

// Forme réelle de market/get-item-templates (relevée le 2026-12-07) : clés par rang, identifiant dans `id`.
const items = {
  "0": { id: 37, type: 1, level: 1, price: 900, buyable: true },
  "1": { id: 69, type: 4, level: 1, price: 2512, buyable: true },
  "37": { id: 5, type: 2, level: 10, price: 4000, buyable: true },
};

test("findItem : cherche par identifiant, pas par rang", () => {
  assert.strictEqual(findItem(items, 37)?.price, 900);
  assert.strictEqual(findItem(items, 5)?.price, 4000);
  assert.strictEqual(findItem(items, 69), undefined); // chapeau : ni arme ni puce
  assert.strictEqual(findItem(items, 1), undefined);
});
