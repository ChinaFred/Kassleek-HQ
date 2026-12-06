const { test } = require("node:test");
const assert = require("node:assert");
const { isStale, STALE_MS } = require("../lib/sync.js");

test("un compte est relu après 5 minutes, ou s'il n'a jamais été lu", () => {
  const at = (ms) => ({ toMillis: () => ms });
  assert.strictEqual(isStale(null, 1000), true);
  assert.strictEqual(isStale(at(0), STALE_MS - 1), false);
  assert.strictEqual(isStale(at(0), STALE_MS), true);
});
