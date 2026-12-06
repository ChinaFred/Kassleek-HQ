const { test } = require("node:test");
const assert = require("node:assert");
const { startGate, MAX_ACCOUNTS } = require("../lib/hqDeployRun.js");

const SHA = "0123456789abcdef0123456789abcdef01234567";
/** Doublures des lectures de startGate ; `repo` (première requête GitHub) compte ses appels. */
function gate({ mode = "hq", used = 0, until = 0 } = {}) {
  const calls = { repo: 0 };
  return {
    calls,
    g: {
      modeOf: async () => mode,
      usedToday: async () => used,
      lockUntil: async () => until,
      repo: async () => {
        calls.repo++;
        return { name: "o/r", token: "t" };
      },
    },
  };
}

test("startDeploy : 10 déploiements du jour atteints, refus sans requête GitHub", async () => {
  const { g, calls } = gate({ used: 10 });
  await assert.rejects(startGate("u", false, { commit: SHA }, g), /Plafond de 10 déploiements par jour/);
  assert.strictEqual(calls.repo, 0);
});

test("startDeploy : mode workflow, commit mal formé ou déploiement en cours, refus sans requête GitHub", async () => {
  for (const [opts, data, msg] of [
    [{ mode: "workflow" }, { commit: SHA }, /mode de déploiement est « workflow »/],
    [{}, { commit: "pas-un-sha" }, /Commit attendu/],
    [{ until: Date.now() + 60_000 }, { commit: SHA }, /déjà en cours/],
  ]) {
    const { g, calls } = gate(opts);
    await assert.rejects(startGate("u", false, data, g), msg);
    assert.strictEqual(calls.repo, 0);
  }
});

test("startDeploy : sous le plafond, le dépôt est ouvert", async () => {
  const { g, calls } = gate({ used: 9 });
  assert.deepStrictEqual(await startGate("u", false, { commit: SHA }, g), { asked: SHA, r: { name: "o/r", token: "t" } });
  assert.strictEqual(calls.repo, 1);
  assert.strictEqual(MAX_ACCOUNTS, 10);
});
