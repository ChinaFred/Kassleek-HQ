const test = require("node:test");
const assert = require("node:assert");
const { pack, unpack } = require("../lib/rawStore.js");

test("rangement : compression sans perte, journal de 700 Ko bien sous 1 Mio", () => {
  const logs = { 98285: Object.fromEntries(Array.from({ length: 3000 }, (_, i) => [i, [[1, 1, `[History] T${i % 64} TP 9/10 MP 3/4 dealt ${i} taken 0 passive 0 | move:3:-; protein:1:-`.repeat(3)]]])) };
  const bytes = pack(logs);
  assert.ok(JSON.stringify(logs).length > 600_000);
  assert.ok(bytes.length < 200_000, `${bytes.length} octets`);
  assert.deepStrictEqual(unpack(bytes), logs);
});
