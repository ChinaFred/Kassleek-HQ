const { test } = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const {
  buildRelease, describeVersion, releaseLine, hashSources, nextNumber, counterFromPublications, actionsOf, folderAndName,
  accountState, deploymentState, hasStrategySection, mergeCounter, parseDeployedVersion, conformity, isTuningFile, versionLabel,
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
  assert.deepStrictEqual(nextNumber(c0, "c8", "h7"), { number: 7, build: 0, counter: { last: 7, lastHash: "h7", lastCommit: "c8", numbers: { c7: 7, c5: 5, c8: 7 } } });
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

test("numéro : un retour à une version ancienne garde l'empreinte de la dernière version (correctif)", () => {
  const c0 = { last: 7, lastHash: "h7", lastCommit: "c7", numbers: { c7: 7, c5: 5 } };
  const back = nextNumber(c0, "c5", "h5");
  assert.strictEqual(back.number, 5);
  assert.deepStrictEqual(back.counter, c0);
  // Sans le correctif, l'empreinte devenait h5 : un nouveau commit aux sources de la version 7 prenait le numéro 8.
  assert.strictEqual(nextNumber(back.counter, "c10", "h7").number, 7);
});

test("un seul numéroteur : publications.json fusionné dans le compteur de HQ", () => {
  const A = "a".repeat(40), B = "b".repeat(40), C = "c".repeat(40), D = "d".repeat(40);
  const pubs = [
    { commit: A, number: 41, published_at: 10 }, { commit: B, number: 42, published_at: 20 },
    { commit: C, number: 44, published_at: 30 }, { commit: "court", number: 99, published_at: 40 },
  ];
  const hq = { last: 43, lastHash: "h43", lastCommit: D, numbers: { [A]: 41, [B]: 40, [D]: 43 } };
  const merged = mergeCounter(hq, pubs);
  // Commit numéroté par le workflow seulement : son numéro ; numéroté des deux côtés : celui de HQ ; entrée invalide ignorée.
  assert.deepStrictEqual(merged.numbers, { [A]: 41, [B]: 40, [C]: 44, [D]: 43 });
  // Le workflow a publié plus loin : plus grand numéro 44, empreinte de HQ oubliée.
  assert.deepStrictEqual([merged.last, merged.lastHash, merged.lastCommit], [44, null, C]);
  assert.strictEqual(nextNumber(merged, C, "x").number, 44);
  assert.strictEqual(nextNumber(merged, "e".repeat(40), "h43").number, 45);
  // HQ devant : compteur gardé tel quel (empreinte comprise).
  const ahead = mergeCounter({ ...hq, last: 50, numbers: { ...hq.numbers, [D]: 50 } }, pubs);
  assert.deepStrictEqual([ahead.last, ahead.lastHash, ahead.lastCommit], [50, "h43", D]);
  // Nouvel éleveur ou fichier vide.
  assert.deepStrictEqual(mergeCounter(null, []), { last: 0, lastHash: null, lastCommit: null, numbers: {} });
  assert.strictEqual(nextNumber(mergeCounter(null, pubs), "f".repeat(40), "h").number, 45);
});

test("DEPLOYED.ts : version annoncée lue (HQ, workflow sans numéro, illisible) et conformité", () => {
  const c = fixture.releases[0];
  const own = parseDeployedVersion(buildRelease(c.state, c.branch, { now: c.now, number: c.number }));
  assert.deepStrictEqual(own, { numero: 31, build: 0, commit: "5b353d5", texte: "Introduit la puce Bandage : soigne sous 40 % de PV" });
  assert.deepStrictEqual(parseDeployedVersion('// x\nexport const DEPLOYED_VERSION = "de569fe \\u2014 Titre"\n'), { numero: null, build: 0, commit: "de569fe", texte: "Titre" });
  for (const bad of ['export const DEPLOYED_VERSION = "inconnue"', 'export const DEPLOYED_VERSION = "3 (zzz) — x"', "rien", null, 'export const DEPLOYED_VERSION = "x\\"']) {
    assert.strictEqual(parseDeployedVersion(bad), null, String(bad));
  }
  assert.strictEqual(conformity(own, { numero: 31, commit: "5b353d5" + "0".repeat(33) }), "conforme");
  assert.strictEqual(conformity(own, { numero: 32, commit: "5b353d5" }), "ecart");
  assert.strictEqual(conformity(own, { numero: 31, commit: "1234567" }), "ecart");
  assert.strictEqual(conformity(own, null), "ecart");
  assert.strictEqual(conformity(null, { numero: 31, commit: "5b353d5" }), "illisible");
});

test("un seul numéroteur : numéro forgé dans publications.json ignoré au-delà du dernier connu + 1000 (correctif)", () => {
  const A = "a".repeat(40), B = "b".repeat(40), C = "c".repeat(40);
  const hq = { last: 43, lastHash: "h43", lastCommit: A, numbers: { [A]: 43 } };
  const pubs = [
    { commit: B, number: 44, published_at: 10 },
    { commit: C, number: Number.MAX_SAFE_INTEGER, published_at: 20 },
    { commit: "d".repeat(40), number: -5, published_at: 30 },
    { commit: "e".repeat(40), number: 50.5, published_at: 40 },
  ];
  const merged = mergeCounter(hq, pubs);
  assert.deepStrictEqual(merged.numbers, { [A]: 43, [B]: 44 });
  assert.strictEqual(merged.last, 44);
  assert.strictEqual(merged.lastCommit, B);
  assert.strictEqual(nextNumber(merged, "f".repeat(40), "x").number, 45);
  // À la limite : dernier connu + 1000 accepté, + 1001 ignoré ; nouvel éleveur : 1000 au plus.
  assert.strictEqual(mergeCounter(hq, [{ commit: C, number: 1043, published_at: 1 }]).last, 1043);
  assert.strictEqual(mergeCounter(hq, [{ commit: C, number: 1044, published_at: 1 }]).last, 43);
  assert.strictEqual(mergeCounter(null, [{ commit: C, number: 1001, published_at: 1 }]).last, 0);
});

test("build : réglage seul (profils, répliques) depuis la dernière version, même numéro et build suivant", () => {
  const c0 = { last: 46, lastHash: "h46", lastCommit: "c46", numbers: { c46: 46, c45: 45 } };
  const b1 = nextNumber(c0, "c47", "h47", ["src/Toolbox/Speeches.ts"]);
  assert.deepStrictEqual([b1.number, b1.build], [46, 1]);
  const b2 = nextNumber(b1.counter, "c48", "h48", ["src/Main/Kassbi_Book.ts", "src/Tests/Test_Tank.ts"]);
  assert.deepStrictEqual([b2.number, b2.build], [46, 2]);
  // Le commit d'un build garde son build ; des sources identiques à la dernière version aussi.
  assert.deepStrictEqual([nextNumber(b2.counter, "c47", "h47").number, nextNumber(b2.counter, "c47", "h47").build], [46, 1]);
  assert.deepStrictEqual(nextNumber(b2.counter, "c49", "h48").build, 2);
  // Logique changée, ou fichiers inconnus : nouveau numéro, build 0.
  const n = nextNumber(b2.counter, "c50", "h50", ["src/Toolbox/Speeches.ts", "src/Brain/BookTurn.ts"]);
  assert.deepStrictEqual([n.number, n.build], [47, 0]);
  assert.deepStrictEqual(nextNumber(b2.counter, "c50", "h50", null).number, 47);
  assert.strictEqual(isTuningFile("src/Main/Kassbi_Subordinate.ts"), false);
  // Libellé et DEPLOYED.ts : « 46.1 (sha) », relu avec son build ; conformité sur le build aussi.
  const state = { commit: "fa3187a" + "0".repeat(33), subject: "s", message: "x\n\nVersion: Répliques" };
  const own = parseDeployedVersion(buildRelease(state, "Master", { now: 1, number: 46, build: 1 }));
  assert.deepStrictEqual(own, { numero: 46, build: 1, commit: "fa3187a", texte: "Répliques" });
  assert.strictEqual(conformity(own, { numero: 46, build: 1, commit: "fa3187a" }), "conforme");
  assert.strictEqual(conformity(own, { numero: 46, build: 0, commit: "fa3187a" }), "ecart");
  assert.strictEqual(versionLabel(46, 1), "46.1");
  assert.strictEqual(versionLabel(46, 0), "46");
});

test("import : build et rangement (47 → 46.1) repris de publications.json, 47 jamais redonné", () => {
  const A = "a".repeat(40), F = "f".repeat(40);
  const hq = { last: 47, lastHash: "h47", lastCommit: F, numbers: { [A]: 46, [F]: 47 } };
  const pubs = [{ commit: A, number: 46, published_at: 1 }, { commit: F, number: 46, build: 1, former_number: 47, published_at: 2 }];
  const c = mergeCounter(hq, pubs);
  assert.strictEqual(c.numbers[F], 46);
  assert.deepStrictEqual(c.builds, { [F]: 1 });
  assert.strictEqual(c.last, 47);
  assert.strictEqual(nextNumber(c, "g".repeat(40), "hg", ["src/Brain/BookTurn.ts"]).number, 48);
  assert.deepStrictEqual(counterFromPublications(pubs).renamed, { [F]: 47 });
  // Rangement refusé : ancien numéro qui n'est pas celui de HQ, ou qui ferait monter.
  assert.strictEqual(mergeCounter(hq, [{ commit: F, number: 3, former_number: 12, published_at: 2 }]).numbers[F], 47);
  assert.strictEqual(mergeCounter({ ...hq, numbers: { [F]: 40 } }, [{ commit: F, number: 45, former_number: 40, published_at: 2 }]).numbers[F], 40);
});
