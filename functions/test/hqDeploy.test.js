const { test } = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const {
  localSources, remoteTree, toRead, planOf, decodeSource, checksState, checkSizes, LIMITS, dataOnly, normalizeAiPath, MAX_PATH,
} = require("../lib/hqDeploy.js");

// Cas de comparaison dépôt / site, alignés sur scripts/deploy/ du dépôt d'IA (ADR-003).
const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/deploy-plan.json"), "utf8"));

test("fixture : plan d'un compte", () => {
  for (const c of fixture.plans) {
    const local = localSources(c.arbre);
    const remote = remoteTree(c.site);
    assert.deepStrictEqual(toRead(local, remote).sort(), c.aLire, c.cas);
    assert.deepStrictEqual(planOf(local, c.code, remote, c.codeSite), c.attendu, c.cas);
  }
});

test("fixture : arbres refusés", () => {
  for (const c of fixture.rejets) assert.throws(() => localSources(c.arbre), new RegExp(c.message), c.cas);
});

test("arborescence du site illisible : erreur, pas de liste vide", () => {
  assert.throws(() => remoteTree({ error: "wrong_token" }), /wrong_token/);
  assert.throws(() => remoteTree(null), /illisible/);
});

test("code du site manquant pour une IA existante : erreur", () => {
  const local = localSources([{ path: "src/a.ts", type: "blob", sha: "a" }]);
  assert.throws(() => planOf(local, { "a.ts": "x" }, remoteTree({ folders: [], files: [{ path: "a.ts" }] }), {}), /Code du site absent/);
});

test("décodage : UTF-8 avec BOM gardé, Windows-1252, fins de ligne en LF", () => {
  assert.strictEqual(decodeSource(Buffer.from("﻿a\r\nb\rc", "utf8"), "x"), "﻿a\nb\nc");
  assert.strictEqual(decodeSource(Buffer.from([0x65, 0xe9]), "x"), "eé");
  assert.throws(() => decodeSource(Buffer.from([0xe9, 0x81]), "x"), /ni UTF-8/);
});

test("checks : échec, en cours, vert, aucun", () => {
  const ok = { name: "test", status: "completed", conclusion: "success" };
  assert.strictEqual(checksState([], []).etat, "aucun");
  assert.strictEqual(checksState([ok], [{ context: "ci", state: "success" }]).etat, "vert");
  assert.strictEqual(checksState([ok, { name: "lint", status: "in_progress" }], []).etat, "en_cours");
  const red = checksState([{ name: "lint", status: "in_progress" }], [{ context: "ci", state: "failure" }]);
  assert.deepStrictEqual([red.etat, red.echecs, red.enCours], ["rouge", ["ci"], ["lint"]]);
  assert.strictEqual(checksState([{ name: "x", status: "completed", conclusion: "skipped" }], []).etat, "vert");
});

test("plafonds de taille : nombre d'IA, taille d'une IA, taille totale, taille inconnue", () => {
  assert.deepStrictEqual(LIMITS, { files: 2000, blob: 1_000_000, total: 20_000_000 });
  const f = (n, size) => ({ path: `${n}.ts`, src: `src/${n}.ts`, blob: "x", size });
  const limits = { files: 2, blob: 10, total: 15 };
  assert.doesNotThrow(() => checkSizes([f("a", 10), f("b", 5)], limits));
  assert.throws(() => checkSizes([f("a", 1), f("b", 1), f("c", 1)], limits), /Trop d'IA dans src\/ : 3, 2 au plus/);
  assert.throws(() => checkSizes([f("a", 11)], limits), /IA trop grande : src\/a\.ts \(11 octets, 10 au plus\)/);
  assert.throws(() => checkSizes([f("a", 10), f("b", 6)], limits), /trop gros : 16 octets, 15 au plus/);
  assert.throws(() => checkSizes([f("a", undefined)], limits), /Taille inconnue/);
  // La taille vient de l'arbre Git.
  const local = localSources([{ path: "src/a.ts", type: "blob", sha: "a", size: 1_000_001 }]);
  assert.throws(() => checkSizes(local.files), /IA trop grande/);
  assert.throws(() => checkSizes(Array.from({ length: 2001 }, (_, i) => f(i, 1))), /2001, 2000 au plus/);
});

test("compte écrit seulement s'il appartient à l'appelant et que son identifiant concorde", () => {
  const { ownedFarmerId } = require("../lib/hqDeploy.js");
  assert.strictEqual(ownedFarmerId("42", { ownerUid: "u", farmerId: 42 }, "u"), 42);
  assert.strictEqual(ownedFarmerId("42", { ownerUid: "v", farmerId: 42 }, "u"), null);
  assert.strictEqual(ownedFarmerId("42", { ownerUid: "u", farmerId: 43 }, "u"), null);
  assert.strictEqual(ownedFarmerId("42", { ownerUid: "u", farmerId: "42" }, "u"), null);
  assert.strictEqual(ownedFarmerId("abc", { ownerUid: "u", farmerId: NaN }, "u"), null);
  assert.strictEqual(ownedFarmerId("42", undefined, "u"), null);
});

test("localSources : caractères de contrôle et segment de plus de 100 caractères refusés", () => {
  const blob = (path) => [{ path, type: "blob", sha: "a", size: 1 }];
  assert.throws(() => localSources(blob("src/a\u0000b.ts")), /Chemin d'IA invalide/);
  assert.throws(() => localSources(blob("src/a\nb.ts")), /Chemin d'IA invalide/);
  assert.throws(() => localSources(blob("src/a\u007fb.ts")), /Chemin d'IA invalide/);
  assert.throws(() => localSources([{ path: "src/d\u001f", type: "tree" }]), /Chemin d'IA invalide/);
  assert.throws(() => localSources(blob(`src/${"x".repeat(98)}.ts`)), /Chemin d'IA invalide/);
  assert.throws(() => localSources([{ path: `src/${"d".repeat(101)}`, type: "tree" }]), /Chemin d'IA invalide/);
  // 100 caractères tout juste : accepté.
  assert.deepStrictEqual(localSources(blob(`src/${"x".repeat(97)}.ts`)).files.map((f) => f.path), [`${"x".repeat(97)}.ts`]);
});

test("localSources : archive _oldLeekScript exclue quelle que soit la casse", () => {
  const local = localSources([
    { path: "src/_OldLeekScript", type: "tree" }, { path: "src/_oldleekscript/a.ts", type: "blob", sha: "a", size: 1 },
    { path: "src/_OLDLEEKSCRIPT/b.ts", type: "blob", sha: "b", size: 1 }, { path: "src/x/_oldLeekScript/c.ts", type: "blob", sha: "c", size: 1 },
  ]);
  assert.deepStrictEqual(local.folders, []);
  // Seule l'archive à la racine de src/ est exclue, comme scripts/deploy/sources.mjs.
  assert.deepStrictEqual(local.files.map((f) => f.path), ["x/_oldLeekScript/c.ts"]);
});

test("dataOnly : un commit de données reprend les checks de son ancêtre testé, pas un commit de code", () => {
  assert.strictEqual(dataOnly(["data/publications.json"]), true);
  assert.strictEqual(dataOnly(["docs/strategies.md", "ChangeLog.md"]), true);
  assert.strictEqual(dataOnly(["data/publications.json", "src/Main.ts"]), false);
  assert.strictEqual(dataOnly(["package.json"]), false);
  assert.strictEqual(dataOnly(["tests/x.test.mjs"]), false);
  assert.strictEqual(dataOnly(["src/README.md"]), false);
  assert.strictEqual(dataOnly([]), false);
});

test("chemin d'IA : 500 caractères au plus", () => {
  assert.strictEqual(MAX_PATH, 500);
  const ok = Array.from({ length: 5 }, () => "a".repeat(99)).join("/");
  assert.strictEqual(normalizeAiPath(ok), ok);
  assert.throws(() => normalizeAiPath(`${ok}/abcd`), /Chemin d'IA invalide/);
});

test("checks : un statut de commit seul (tickets/tests) compte comme un contrôle ; en attente ou rouge, il bloque", () => {
  // Commit poussé par GITHUB_TOKEN : aucun check-run, seulement le statut posé par le workflow du ticket.
  assert.strictEqual(checksState([], [{ context: "tickets/tests", state: "success" }]).etat, "vert");
  assert.strictEqual(checksState([], [{ context: "tickets/tests", state: "pending" }]).etat, "en_cours");
  assert.strictEqual(checksState([], [{ context: "tickets/tests", state: "error" }]).etat, "rouge");
  const ok = { name: "test", status: "completed", conclusion: "success" };
  assert.strictEqual(checksState([ok], [{ context: "tickets/tests", state: "failure" }]).etat, "rouge");
});
