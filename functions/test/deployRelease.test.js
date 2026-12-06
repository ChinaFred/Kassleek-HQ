const { test } = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const {
  buildRelease, describeVersion, releaseLine, hashSources, nextNumber, counterFromPublications, actionsOf, folderAndName,
  accountState, deploymentState, hasStrategySection,
} = require("../lib/deployRelease.js");
const { localSources, remoteTree, planOf } = require("../lib/hqDeploy.js");

// Sorties de scripts/deploy/release.mjs et publications.mjs du dépôt d'IA sur des cas fixes (ADR-003, étape 2).
const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/deploy-release.json"), "utf8"));

test("DEPLOYED.ts : contenu identique à release.mjs (buildContent)", () => {
  for (const c of fixture.releases) {
    assert.strictEqual(buildRelease(c.state, c.branch, { now: c.now, number: c.number }), c.attendu, c.cas);
  }
});

test("DEPLOYED.ts : la ligne Version : écrite par l'IA est lue par LOG_VERSION (archive.ts)", () => {
  const LOG_VERSION = /^Version : (?:(\d+) \()?([0-9a-f]{7,40})\)? — (.*)$/;
  const c = fixture.releases[0];
  const constant = JSON.parse(releaseLine(buildRelease(c.state, c.branch, { now: c.now, number: c.number })).split(" = ")[1]);
  const m = LOG_VERSION.exec(`Version : ${constant}`);
  assert.deepStrictEqual([m[1], m[2], m[3]], ["31", "5b353d5", "Introduit la puce Bandage : soigne sous 40 % de PV"]);
  assert.strictEqual(describeVersion({ commit: null, subject: "x", message: "" }, 3), null);
});

test("DEPLOYED.ts : même version, même constante, quelle que soit la date", () => {
  const c = fixture.releases[0];
  const a = buildRelease(c.state, c.branch, { now: 1, number: 31 });
  const b = buildRelease(c.state, c.branch, { now: 999999, number: 31 });
  assert.notStrictEqual(a, b);
  assert.strictEqual(releaseLine(a), releaseLine(b));
  assert.notStrictEqual(releaseLine(a), releaseLine(buildRelease(c.state, c.branch, { now: 1, number: 32 })));
  assert.strictEqual(releaseLine(null), null);
});

test("empreinte des sources : identique à hashSources de publications.mjs", () => {
  assert.strictEqual(hashSources(Object.fromEntries(fixture.hash.fichiers)), fixture.hash.attendu);
});

test("numéro : même règle que nextVersionNumber (commit déjà numéroté, sinon plus grand + 1)", () => {
  const numbers = {};
  for (const p of fixture.numeros.publications) numbers[p.commit] = p.number;
  const counter = { last: 7, lastHash: "h7", lastCommit: "c2", numbers };
  for (const [commit, attendu] of fixture.numeros.attendus.slice(0, 2)) assert.strictEqual(nextNumber(counter, commit, "autre").number, attendu, commit);
  assert.strictEqual(nextNumber(null, "c9", "h").number, fixture.numeros.attendus[2][1]);
});

test("numéro : sources identiques à la dernière version, même numéro ; compteur mis à jour", () => {
  const c0 = { last: 7, lastHash: "h7", lastCommit: "c7", numbers: { c7: 7, c5: 5 } };
  assert.deepStrictEqual(nextNumber(c0, "c8", "h7"), { number: 7, counter: { last: 7, lastHash: "h7", lastCommit: "c8", numbers: { c7: 7, c5: 5, c8: 7 } } });
  // Retour à un commit déjà publié : son numéro, sans faire monter le compteur.
  assert.deepStrictEqual(nextNumber(c0, "c5", "h5").counter.last, 7);
  assert.strictEqual(nextNumber(c0, "c5", "h5").number, 5);
  // Code changé : un de plus.
  const next = nextNumber(c0, "c9", "h9");
  assert.strictEqual(next.number, 8);
  assert.strictEqual(nextNumber(next.counter, "c9", "h9").number, 8);
  // Historique importé (pas d'empreinte) : le nouveau commit continue la numérotation.
  assert.strictEqual(nextNumber({ last: 3, lastHash: null, lastCommit: "c3", numbers: { c3: 3 } }, "c4", "h").number, 4);
});

test("import de publications.json : numéros par commit, plus grand numéro, dernier commit publié", () => {
  assert.deepStrictEqual(counterFromPublications(fixture.import.publications), fixture.import.attendu);
  assert.deepStrictEqual(counterFromPublications([]), { last: 0, lastHash: null, lastCommit: null, numbers: {} });
  assert.throws(() => counterFromPublications({}), /pas une liste/);
});

test("ordre des écritures : dossiers (moins profonds d'abord), IA à créer, IA à mettre à jour ; rien à supprimer", () => {
  const local = localSources([
    { path: "src/b", type: "tree" }, { path: "src/a", type: "tree" }, { path: "src/a/x", type: "tree" },
    { path: "src/a/x/n.ts", type: "blob", sha: "1", size: 1 }, { path: "src/b/m.ts", type: "blob", sha: "2", size: 1 },
    { path: "src/z.ts", type: "blob", sha: "3", size: 1 }, { path: "src/c.ts", type: "blob", sha: "4", size: 1 },
  ]);
  const remote = remoteTree({ folders: ["b", "vieux"], files: [{ path: "z.ts" }, { path: "c.ts" }, { path: "vieux/v.ts" }, { path: "DEPLOYED.ts" }] });
  const code = { "a/x/n.ts": "n", "b/m.ts": "m", "z.ts": "z2", "c.ts": "c" };
  const plan = planOf(local, code, remote, { "z.ts": "z1", "c.ts": "c" });
  assert.deepStrictEqual(actionsOf(plan), [
    { kind: "dossier", path: "a" }, { kind: "dossier", path: "a/x" },
    { kind: "creer", path: "a/x/n.ts" }, { kind: "creer", path: "b/m.ts" },
    { kind: "maj", path: "z.ts" },
  ]);
  assert.deepStrictEqual(folderAndName("a/x/n.ts"), { folder: "a/x", name: "n.ts" });
  assert.deepStrictEqual(folderAndName("DEPLOYED.ts"), { folder: "", name: "DEPLOYED.ts" });
});

test("reprise : un compte déjà à jour n'a rien à écrire", () => {
  const local = localSources([{ path: "src/a.ts", type: "blob", sha: "1", size: 1 }]);
  const plan = planOf(local, { "a.ts": "a" }, remoteTree({ folders: [], files: [{ path: "a.ts" }] }), { "a.ts": "a" });
  assert.deepStrictEqual(actionsOf(plan), []);
});

test("états : compte ok, partiel, échec ; déploiement en cours puis global", () => {
  assert.strictEqual(accountState(5, null), "ok");
  assert.strictEqual(accountState(0, null), "ok");
  assert.strictEqual(accountState(3, "Leek Wars refuse"), "partiel");
  assert.strictEqual(accountState(0, "Leek Wars refuse"), "échec");
  assert.strictEqual(deploymentState(["ok", "en cours"]), "en cours");
  assert.strictEqual(deploymentState(["ok", "en attente"]), "en cours");
  assert.strictEqual(deploymentState(["ok", "ok"]), "ok");
  assert.strictEqual(deploymentState(["échec", "échec"]), "échec");
  assert.strictEqual(deploymentState(["ok", "échec"]), "partiel");
  assert.strictEqual(deploymentState([]), "échec");
});

test("ligne Stratégie: (messageHasStrategySection)", () => {
  assert.strictEqual(hasStrategySection("feat: x\n\nStratégie: soigne plus tôt"), true);
  assert.strictEqual(hasStrategySection("feat: x\n\nstrategie : abc"), true);
  assert.strictEqual(hasStrategySection("feat: x\n\nStratégie: ab"), false);
  assert.strictEqual(hasStrategySection("feat: x"), false);
});
