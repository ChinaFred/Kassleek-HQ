const { test } = require("node:test");
const assert = require("node:assert");
const { startGate, parseConfirmed, MAX_ACCOUNTS, lockBlocks, ticketRefusal, DAILY_CAPS } = require("../lib/hqDeployRun.js");
const { pathHash } = require("../lib/deployTrash.js");

const SHA = "0123456789abcdef0123456789abcdef01234567";
/** Doublures des lectures de startGate ; `repo` (première requête GitHub) compte ses appels. */
function gate({ mode = "hq", used = 0, until = 0, usedByKind = null } = {}) {
  const calls = { repo: 0 };
  return {
    calls,
    g: {
      modeOf: async () => mode,
      usedToday: async (uid, kind) => (usedByKind ? usedByKind[kind] ?? 0 : used),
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
  assert.deepStrictEqual(await startGate("u", false, { commit: SHA }, g), {
    asked: SHA, version: null, supprimer: false, confirmes: null, r: { name: "o/r", token: "t" },
  });
  assert.strictEqual(calls.repo, 1);
  assert.strictEqual(MAX_ACCOUNTS, 10);
});

test("startDeploy : une version au lieu d'un commit ; les deux, ou une version mal formée, refusés sans requête GitHub", async () => {
  const { g } = gate();
  const res = await startGate("u", false, { version: 40 }, g);
  assert.strictEqual(res.asked, null);
  assert.strictEqual(res.version, 40);
  for (const [data, msg] of [
    [{ commit: SHA, version: 40 }, /pas les deux/],
    [{ version: 0 }, /Version attendue/],
    [{ version: "40" }, /Version attendue/],
    [{ version: 1.5 }, /Version attendue/],
    [{}, /Commit attendu/],
  ]) {
    const { g: g2, calls } = gate();
    await assert.rejects(startGate("u", false, data, g2), msg);
    assert.strictEqual(calls.repo, 0);
  }
});

test("startDeploy : refus de plafond et de verrou marqués pour ticketDeploy (details.raison)", async () => {
  for (const [opts, raison] of [[{ used: 10 }, "plafond"], [{ until: Date.now() + 60_000 }, "verrou"]]) {
    const { g } = gate(opts);
    await assert.rejects(startGate("u", false, { commit: SHA }, g), (e) => e.details?.raison === raison);
  }
});

test("startDeploy : corbeille seulement sur supprimer === true, avec la liste confirmée", async () => {
  const corbeille = { 12: ["Old/a.ts", "Old"] };
  for (const [supprimer, attendu] of [[true, true], ["true", false], [1, false], [undefined, false], [false, false]]) {
    const { g } = gate();
    const res = await startGate("u", false, { commit: SHA, supprimer, corbeille }, g);
    assert.strictEqual(res.supprimer, attendu, String(supprimer));
    assert.deepStrictEqual(res.confirmes, attendu ? { 12: [pathHash("Old/a.ts"), pathHash("Old")] } : null);
  }
  // supprimer sans liste : refus avant toute requête GitHub.
  const { g, calls } = gate();
  await assert.rejects(startGate("u", false, { commit: SHA, supprimer: true }, g), /Liste de la corbeille refusée/);
  assert.strictEqual(calls.repo, 0);
});

test("liste confirmée : forme, plafonds et chemins validés", () => {
  for (const [raw, msg] of [
    [null, /objet attendu/], [["a"], /objet attendu/], [{ abc: [] }, /identifiant de compte/], [{ 1: "a" }, /liste attendue/],
    [{ 1: [3] }, /chemin attendu/], [{ 1: ["../x"] }, /Chemin d'IA invalide/], [{ 1: ["a".repeat(501)] }, /Chemin d'IA invalide/],
    [{ 1: Array.from({ length: 201 }, (_, i) => `f${i}`) }, /200 chemins au plus/],
    [Object.fromEntries(Array.from({ length: MAX_ACCOUNTS + 1 }, (_, i) => [i + 1, []])), /10 comptes au plus/],
  ]) assert.throws(() => parseConfirmed(raw), msg);
  assert.deepStrictEqual(parseConfirmed({ 7: ["a\\b.ts", "a/b.ts"] }), { 7: [pathHash("a/b.ts")] });
});

test("ticket : plafond à part (20 par jour), le plafond de l'administrateur n'est pas consommé (correctif)", async () => {
  // L'administrateur a fait ses 10 déploiements : un ticket passe encore, et inversement.
  const { g } = gate({ usedByKind: { hqdeploy: 10, ticketlaunch: 0 } });
  assert.strictEqual((await startGate("u", true, { commit: SHA }, g, "ticket")).asked, SHA);
  await assert.rejects(startGate("u", true, { commit: SHA }, g), (e) => e.details?.raison === "plafond");
  const { g: g2 } = gate({ usedByKind: { hqdeploy: 0, ticketlaunch: 20 } });
  await assert.rejects(startGate("u", true, { commit: SHA }, g2, "ticket"), /Plafond de 20 déploiements par ticket/);
  assert.strictEqual((await startGate("u", true, { commit: SHA }, g2)).asked, SHA);
  assert.deepStrictEqual(DAILY_CAPS, { hq: { kind: "hqdeploy", max: 10 }, ticket: { kind: "ticketlaunch", max: 20 } });
});

test("ticket : seulement la tête actuelle de la branche par défaut, jamais un retour arrière (correctif)", () => {
  const info = { tete: true, sha7: "abcdef1", branche: "Master" };
  assert.strictEqual(ticketRefusal(info, false, null), null);
  const old = ticketRefusal({ ...info, tete: false }, false, null);
  assert.match(old, /n'est plus la tête de la branche Master/);
  const back = ticketRefusal(info, true, 43);
  assert.match(back, /Retour arrière refusé pour un ticket : la version 43/);
  // Le workflow du ticket ne réessaie que sur « en cours » : ces refus ne doivent pas le contenir.
  for (const m of [old, back]) assert.doesNotMatch(m, /en cours/i);
});

test("verrou : la réservation d'un ticket ne bloque que les autres déploiements", () => {
  const now = 1_000_000;
  assert.strictEqual(lockBlocks({ until: now + 1, deploymentId: "t1" }, "t1", now), false);
  assert.strictEqual(lockBlocks({ until: now + 1, deploymentId: "t1" }, "autre", now), true);
  assert.strictEqual(lockBlocks({ until: now, deploymentId: "t1" }, "autre", now), false);
  assert.strictEqual(lockBlocks({}, "autre", now), false);
});
