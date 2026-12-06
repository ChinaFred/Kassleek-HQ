const { test } = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const {
  leekAis, emptyFolders, trashOf, accountTrash, keptDependencies, dependenciesOf, confirmedOnly, pathHash, MAX_TRASH,
  MAX_CODE_BYTES,
} = require("../lib/deployTrash.js");
const { localSources, remoteTree, planOf } = require("../lib/hqDeploy.js");
const { accountState } = require("../lib/deployRelease.js");

// Corbeille d'un compte (ADR-003, étape 3) : ordre et exclusions repris de scripts/deploy/deploy.mjs du dépôt d'IA.
const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/deploy-trash.json"), "utf8"));

/** Corbeille d'un cas, calculée comme `trashOfAccount` (hqDeploy.ts), le code du site lu dans la fixture. */
async function trashOfCase(c) {
  const local = localSources(c.arbre);
  const remote = remoteTree(c.site);
  const plan = planOf(local, c.code, remote, c.codeSite);
  const readSite = async (p) => {
    if (typeof c.codeGardees[p] !== "string") throw new Error("ai/read refusé");
    return c.codeGardees[p];
  };
  return accountTrash({ plan, remote, local, localCode: c.code, used: leekAis(c.farmer, c.leekAisArbre), readSite, max: c.max });
}

test("fixture : corbeille d'un compte (liste, exclusions, dépendances, ordre)", async () => {
  for (const c of fixture.cas) assert.deepStrictEqual(await trashOfCase(c), c.attendu, c.cas);
});

test("fixture : dépendance ou code illisible, aucune suppression", async () => {
  for (const c of fixture.refus) await assert.rejects(trashOfCase(c), (e) => e.message.includes(c.message), c.cas);
});

test("dépendances : include et import cherchés ; vues seulement dans le code brut, non strictes", () => {
  assert.deepStrictEqual(dependenciesOf('include("a")\nimport { b } from "./b.js"\nexport * from "../c.js"\nimport "./d"\nconst e = import("./e.js")\n// include("f")'), [
    { kind: "include", spec: "a", strict: true }, { kind: "import", spec: "./b.js", strict: true },
    { kind: "import", spec: "../c.js", strict: true }, { kind: "import", spec: "./d", strict: true },
    { kind: "import", spec: "./e.js", strict: true }, { kind: "include", spec: "f", strict: false },
  ]);
});

test("dépendances : code hostile lu en temps linéaire", () => {
  const started = Date.now();
  dependenciesOf("import ".repeat(50_000) + "/*".repeat(50_000));
  assert.ok(Date.now() - started < 2000, `${Date.now() - started} ms`);
});

test("dépendances : plus de N IA du site à lire, ou code trop gros, aucune suppression", async () => {
  const files = ["a", "b", "c"];
  const code = { a: 'include("b")', b: 'include("c")', c: "" };
  const read = async (p) => ({ code: code[p], fromRepo: false });
  await assert.rejects(keptDependencies(["a"], files, files, read, 2), /Plus de 2 IA du site/);
  assert.deepStrictEqual([...(await keptDependencies(["a"], files, files, read, 3))], [["b", ["a"]], ["c", ["b"]]]);
  // Le code du dépôt ne compte pas dans le plafond de lectures.
  const repoA = async (p) => ({ code: code[p], fromRepo: p === "a" });
  assert.strictEqual((await keptDependencies(["a"], files, files, repoA, 2)).size, 2);
  const big = async () => ({ code: "x".repeat(MAX_CODE_BYTES + 1), fromRepo: false });
  await assert.rejects(keptDependencies(["a"], files, files, big), /trop gros/);
});

test("confirmation : seuls les chemins vus par l'éleveur partent", () => {
  const trash = { ia: ["a.ts", "b.ts"], dossiers: ["X"], gardees: [], dossiersGardes: [], refus: null };
  const r = confirmedOnly(trash, new Set([pathHash("a.ts"), pathHash("X")]));
  assert.deepStrictEqual(r.trash.ia, ["a.ts"]);
  assert.deepStrictEqual(r.trash.dossiers, ["X"]);
  assert.deepStrictEqual(r.nonConfirmees, ["b.ts"]);
  assert.deepStrictEqual(confirmedOnly(trash, new Set()).trash.ia, []);
  // Empreinte sensible à la casse : « A.ts » confirmé ne vaut pas « a.ts ».
  assert.deepStrictEqual(confirmedOnly(trash, new Set([pathHash("A.ts")])).trash.ia, []);
});

test("corbeille : plafond de 200 suppressions par compte", () => {
  assert.strictEqual(MAX_TRASH, 200);
  const files = Array.from({ length: 201 }, (_, i) => `f${String(i).padStart(3, "0")}.ts`);
  assert.ok(files.length > MAX_TRASH);
  const remote = { folders: [], files };
  const local = { folders: [], files: [] };
  const plan = { siteSeulement: files, dossiersSiteSeulement: [] };
  assert.match(trashOf(plan, remote, local, new Map()).refus, /201 suppressions .* 200 au plus/);
  assert.strictEqual(trashOf({ ...plan, siteSeulement: files.slice(0, 200) }, remote, local, new Map()).refus, null);
});

test("poireaux : leek_ais de l'arbre ajouté à farmer/get ; forme inattendue refusée", () => {
  const used = leekAis({ leeks: { 1: { name: "K", ai_path: "a.ts" } } }, { 1: "b.ts", 9: "a.ts" });
  assert.deepStrictEqual([...used], [["a.ts", { path: "a.ts", poireaux: ["K", "poireau 9"] }], ["b.ts", { path: "b.ts", poireaux: ["K"] }]]);
  assert.throws(() => leekAis({ leeks: {} }, ["a.ts"]), /leek_ais/);
  assert.throws(() => leekAis({ leeks: {} }, { 1: 3 }), /leek_ais/);
  assert.strictEqual(leekAis({ leeks: {} }, undefined).size, 0);
});

test("poireaux : affectation illisible, aucune suppression possible", () => {
  assert.throws(() => leekAis(null), /Poireaux du compte illisibles/);
  assert.throws(() => leekAis({}), /Poireaux du compte illisibles/);
  assert.throws(() => leekAis({ leeks: { 1: { name: "Kassbi" } } }), /IA du poireau Kassbi illisible/);
  assert.throws(() => leekAis({ leeks: { 1: { name: "Kassbi", ai_path: 3 } } }), /IA du poireau Kassbi illisible/);
  assert.deepStrictEqual([...leekAis({ leeks: { 1: { name: "K", ai_path: null } } })], []);
});

test("dossiers : un échec de suppression d'IA garde son dossier et ses parents", () => {
  // Au moment d'écrire, la tâche refait le calcul avec les IA dont la suppression a échoué.
  const r = emptyFolders(["A/B", "A", "C"], ["A/B/raté.ts"], ["Main"]);
  assert.deepStrictEqual(r, { vides: ["C"], nonVides: ["A/B", "A"] });
  // Un dossier gardé hors candidats (dossier du dépôt) sous un candidat le garde aussi.
  assert.deepStrictEqual(emptyFolders(["A"], [], ["A/Main"]), { vides: [], nonVides: ["A"] });
  // Préfixe de nom sans être sous-dossier : « AB/x.ts » ne garde pas « A ».
  assert.deepStrictEqual(emptyFolders(["A"], ["AB/x.ts"], []), { vides: ["A"], nonVides: [] });
});

test("état d'un compte : corbeille en erreur ou refusée, compte partiel", () => {
  assert.strictEqual(accountState(5, null), "ok");
  assert.strictEqual(accountState(5, null, true), "partiel");
  assert.strictEqual(accountState(0, "x", true), "échec");
});

test("confirmedOnly : seule la partie confirmée part à la corbeille", () => {
  const { confirmedOnly, pathHash } = require("../lib/deployTrash.js");
  const trash = { ia: ["Old/a.ts", "Old/b.ts"], dossiers: ["Old"], gardees: [], dossiersGardes: [], refus: null };
  const r = confirmedOnly(trash, new Set([pathHash("Old/a.ts")]));
  assert.deepStrictEqual(r.trash.ia, ["Old/a.ts"]);
  assert.deepStrictEqual(r.trash.dossiers, []);
  assert.deepStrictEqual(r.nonConfirmees, ["Old/b.ts", "Old"]);
});
