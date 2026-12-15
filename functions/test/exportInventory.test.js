const test = require("node:test");
const assert = require("node:assert");
const { inventoryExport } = require("../lib/exportFights");

test("inventoryExport : stock, habs et équipements nommés ; aucun autre champ du compte ne sort", () => {
  const out = inventoryExport({
    farmerId: 17875, name: "Kassbinette", habs: 1200, ownerUid: "u", credentials: { password: "x" }, token: "t",
    inventoryAt: { toMillis: () => 5 }, inventory: { weapons: [{ template: 45, quantity: 1 }], chips: [], components: [], fights: 3 },
    loadouts: [{ name: "A" }],
  });
  assert.deepStrictEqual(Object.keys(out).sort(),
    ["chips", "components", "farmerId", "habs", "inventoryAt", "inventoryError", "loadouts", "name", "weapons"]);
  assert.deepStrictEqual(out.weapons, [{ template: 45, quantity: 1 }]);
  assert.strictEqual(out.inventoryAt, 5);
  assert.strictEqual(inventoryExport({ farmerId: 1 }).weapons, null);
});
