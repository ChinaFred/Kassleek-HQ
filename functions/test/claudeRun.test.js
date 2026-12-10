const test = require("node:test");
const assert = require("node:assert");
const { runningNow, runPath, MARGIN_S } = require("../lib/claudeRun.js");

test("marqueur : en cours tant que l'échéance n'est pas passée", () => {
  const now = 1_000_000;
  assert.strictEqual(runningNow({ until: now + 1 }, now), true);
  assert.strictEqual(runningNow({ until: now }, now), false, "échéance atteinte : marqueur orphelin libéré");
  assert.strictEqual(runningNow({ until: now - 60_000 }, now), false);
});

test("marqueur : absent ou sans échéance lisible, rien ne court", () => {
  assert.strictEqual(runningNow(undefined, 0), false);
  assert.strictEqual(runningNow(null, 0), false);
  assert.strictEqual(runningNow({}, 0), false);
  assert.strictEqual(runningNow({ until: "9999999999999" }, 0), false);
});

test("marqueur : chemin lu par l'app et marge sur le délai de la Function", () => {
  assert.strictEqual(runPath("u1", "advise-42"), "users/u1/claudeRuns/advise-42");
  assert.ok(MARGIN_S > 0);
});
