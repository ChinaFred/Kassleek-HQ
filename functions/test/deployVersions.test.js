const { test } = require("node:test");
const assert = require("node:assert");
const {
  originOf, importKey, importId, legacyId, fileEntries, importPlan, latestByAccount, accountsOnline, resolveVersion, rollbackPlan,
  checksRefusal, parseAccounts, parseVersion, versionsList, cleanEntry, MAX_ENTRIES,
} = require("../lib/deployVersions.js");

const A = "a".repeat(40), B = "b".repeat(40), C = "c".repeat(40);
const accounts = [{ farmerId: 1, name: "Kassbi" }, { farmerId: 2, name: "Kassbinette" }];
const pub = (o) => ({ id: o.commit.slice(0, 7), subject: "s", message: "", ...o });

test("origine : champ origin connu, sinon hq (source ou deploymentId) ou workflow ; valeur étrangère : inconnu", () => {
  assert.strictEqual(originOf({ origin: "ticket" }), "ticket");
  assert.strictEqual(originOf({ origin: "robot" }), "inconnu");
  assert.strictEqual(originOf({ source: "hq" }), "hq");
  assert.strictEqual(originOf({ deploymentId: "x" }), "hq");
  assert.strictEqual(originOf({ account: "Kassbi" }), "workflow");
});

test("import de publications.json : un commit republié sur le même compte n'écrase plus, l'ancien id n'est pas doublé", () => {
  const raw = [
    pub({ account: "Kassbi", commit: A, number: 40, published_at: 100 }),
    pub({ account: "Kassbi", commit: B, number: 41, published_at: 200 }),
    pub({ account: "Kassbi", commit: A, number: 40, published_at: 300, origin: "workflow", run_id: 7 }),
    pub({ account: "Autre", commit: C, number: 3, published_at: 400 }),
    { account: "Kassbi", id: "x", commit: null, published_at: 1 },
    "n'importe quoi",
  ];
  const { entries, invalid } = fileEntries(raw, new Set(["Kassbi"]));
  assert.strictEqual(invalid, 2);
  assert.strictEqual(entries.length, 3);
  assert.strictEqual(fileEntries(raw, null).entries.length, 4);
  // Avant : deux documents `Kassbi-aaaaaaa` (le second écrasait le premier) ; maintenant un id par publication.
  assert.strictEqual(legacyId(entries[0]), legacyId(entries[2]));
  assert.notStrictEqual(importId("u1", entries[0]), importId("u1", entries[2]));
  // Déjà rangée sous l'ancien id (clé compte|version|date) : pas réimportée.
  const todo = importPlan(entries, [importKey({ account: "Kassbi", id: "bbbbbbb", published_at: 200 })]);
  assert.deepStrictEqual(todo.map((p) => p.published_at), [100, 300]);
  assert.deepStrictEqual(todo.map((p) => p.origin), ["workflow", "workflow"]);
  // Deux fois la même entrée dans le fichier : une seule écriture.
  assert.strictEqual(importPlan([entries[0], entries[0]], []).length, 1);
  assert.throws(() => fileEntries({}, null), /pas une liste/);
});

test("en ligne par compte : publication la plus récente toutes origines, par farmerId sinon par nom ; déploiement HQ non ok signalé", () => {
  const pubs = [
    pub({ account: "Kassbi", commit: A, number: 40, published_at: 100, message: "x\n\nVersion: Quarante\nStratégie: rien", run_id: 12, tag: "leek-1" }),
    pub({ account: "Kassbi", commit: B, number: 41, published_at: 200, source: "hq", farmerId: 1, deploymentId: "d1", actor: "moi@x" }),
    pub({ account: "Kassbinette", commit: A, number: 40, published_at: 150 }),
    // Même nom, autre compte (farmerId étranger) : ignorée.
    pub({ account: "Kassbinette", commit: C, number: 42, published_at: 900, farmerId: 99 }),
  ];
  const latest = latestByAccount(accounts, pubs);
  assert.strictEqual(latest.get(1).commit, B);
  assert.strictEqual(latest.get(2).commit, A);
  const deployments = [
    { id: "d1", createdAt: 1000, numero: 41, comptes: { 1: { etat: "ok" }, 2: { etat: "échec", erreur: "Leek Wars : rate_limit" } } },
    { id: "d0", createdAt: 500, numero: 39, comptes: { 1: { etat: "partiel" } } },
  ];
  const out = accountsOnline(accounts, pubs, deployments, "o/r");
  assert.deepStrictEqual(out[0], {
    farmerId: 1, name: "Kassbi", numero: 41, build: 0, commit: B, sha7: "bbbbbbb", titre: "s", publishedAt: 200, origin: "hq", actor: "moi@x",
    deploymentId: "d1", deploiementHq: null,
  });
  assert.deepStrictEqual(out[1].deploiementHq, { id: "d1", numero: 41, build: 0, etat: "échec", erreur: "Leek Wars : rate_limit", createdAt: 1000 });
  assert.strictEqual(out[1].origin, "workflow");
  const first = accountsOnline(accounts, [pubs[0]], [], "o/r")[0];
  assert.strictEqual(first.titre, "Quarante");
  assert.strictEqual(first.runUrl, "https://github.com/o/r/actions/runs/12");
  assert.strictEqual(first.tag, "leek-1");
  const none = accountsOnline(accounts, [], [], "o/r")[1];
  assert.deepStrictEqual([none.numero, none.commit, none.origin, none.deploiementHq], [null, null, "inconnu", null]);
});

test("version résolue en commit : publication la plus récente, sinon compteur de HQ ; inconnue : null", () => {
  const pubs = [pub({ account: "Kassbi", commit: A, number: 40, published_at: 100 }), pub({ account: "Kassbi", commit: B, number: 40, published_at: 200 })];
  assert.strictEqual(resolveVersion(40, pubs, {}), B);
  assert.strictEqual(resolveVersion(43, pubs, { [C]: 43, short: 43 }), C);
  assert.strictEqual(resolveVersion(44, pubs, { [C]: 43 }), null);
  assert.strictEqual(resolveVersion(44, pubs, null), null);
});

test("retour arrière : compte qui recule vers une version plus ancienne, version remplacée la plus grande", () => {
  const online = new Map([
    [1, pub({ account: "Kassbi", commit: C, number: 44, published_at: 1 })],
    [2, pub({ account: "Kassbinette", commit: B, number: 42, published_at: 1 })],
  ]);
  assert.deepStrictEqual(rollbackPlan({ numero: 40, commit: A }, online, [1, 2]), { retour: true, versionRemplacee: 44, parCompte: { 1: 44, 2: 42 } });
  // Compte visé déjà à cette version, ou en retard sur elle : pas de retour pour lui.
  assert.deepStrictEqual(rollbackPlan({ numero: 42, commit: B }, online, [2]), { retour: false, versionRemplacee: null, parCompte: { 2: null } });
  assert.deepStrictEqual(rollbackPlan({ numero: 44, commit: C }, online, [1, 2]).retour, false);
  // Nouvelle version (pas encore numérotée) : jamais un retour.
  assert.strictEqual(rollbackPlan({ numero: null, commit: A }, online, [1, 2]).retour, false);
  assert.deepStrictEqual(rollbackPlan({ numero: 40, commit: A }, new Map(), [1]).parCompte, { 1: null });
});

test("règle des contrôles : retour vers une version publiée, seuls rouge et illisible bloquent ; autre cible, vert exigé", () => {
  for (const etat of ["vert", "aucun", "en_cours"]) assert.strictEqual(checksRefusal(etat, undefined, true), null, etat);
  assert.match(checksRefusal("rouge", undefined, true), /en échec/);
  assert.match(checksRefusal("illisible", "jeton", true), /jeton/);
  assert.strictEqual(checksRefusal("vert", undefined, false), null);
  assert.match(checksRefusal("aucun", undefined, false), /Aucun check/);
  assert.match(checksRefusal("en_cours", undefined, false), /en cours/);
  assert.match(checksRefusal("rouge", undefined, false), /en échec/);
  assert.match(checksRefusal("illisible", undefined, false), /illisibles/);
});

test("comptes visés : tous par défaut ; sous-ensemble des comptes de l'appelant, sans doublon", () => {
  assert.deepStrictEqual(parseAccounts(undefined, [1, 2, 3], 10), [1, 2, 3]);
  assert.deepStrictEqual(parseAccounts([3, 1], [1, 2, 3], 10), [1, 3]);
  for (const [raw, msg] of [[[], /non vide/], ["1", /non vide/], [[4], /inconnu/], [[1, 1], /double/], [[0], /invalide/], [["1"], /invalide/], [[1, 2, 3], /2 comptes au plus/]]) {
    assert.throws(() => parseAccounts(raw, [1, 2, 3], msg.source.includes("2 comptes") ? 2 : 10), msg);
  }
  assert.strictEqual(parseVersion(undefined), null);
  assert.strictEqual(parseVersion(7), 7);
  assert.throws(() => parseVersion(-1), /Version attendue/);
});

test("liste des versions : de la plus récente à la plus ancienne, origines, comptes où elle est en ligne", () => {
  const pubs = [
    pub({ account: "Kassbi", commit: A, number: 40, published_at: 100, message: "f\n\nVersion: Quarante\nStratégie: plus vite" }),
    pub({ account: "Kassbinette", commit: A, number: 40, published_at: 110 }),
    pub({ account: "Kassbi", commit: B, number: 41, published_at: 200, source: "hq", farmerId: 1 }),
    pub({ account: "Kassbi", commit: A, number: 40, published_at: 300, origin: "hq", farmerId: 1, rollback_of: 41 }),
    pub({ account: "Kassbi", commit: C, number: null, published_at: 50 }),
  ];
  const list = versionsList(pubs, accounts);
  assert.deepStrictEqual(list.map((v) => v.numero), [41, 40]);
  assert.deepStrictEqual(list[1], {
    numero: 40, build: 0, commit: A, sha7: "aaaaaaa", titre: "s", strategie: null, firstPublishedAt: 100, lastPublishedAt: 300,
    origins: ["workflow", "hq"], comptesEnLigne: [1, 2],
  });
  assert.deepStrictEqual(list[0].comptesEnLigne, []);
  assert.strictEqual(versionsList([pubs[0]], accounts)[0].strategie, "plus vite");
});

test("publications.json non fiable : seuls les champs connus, typés et bornés sont gardés (correctif)", () => {
  const forged = {
    account: "Kassbi", id: "aaaaaaa", commit: A, published_at: 100, number: 40, published_at_iso: "2026-12-08T21:28:18Z",
    subject: "s".repeat(600), message: "m".repeat(20_000), committed_at: 90, has_strategy_section: true,
    changes: { created: 1, updated: 2, deleted_files: 0, deleted_folders: 0, extra: 9 },
    origin: "workflow", actor: "a".repeat(150), run_id: 12, tag: "leek-20261208-2127", head_commit: B, tickets: [3, 4],
    // Champs que seul le serveur écrit : écartés.
    source: "hq", deploymentId: "d1", farmerId: 2, ownerUid: "autre", rollback_of: 39, dirty: true, __proto__x: 1,
  };
  const clean = cleanEntry(forged);
  assert.deepStrictEqual(Object.keys(clean).sort(), [
    "account", "actor", "changes", "commit", "committed_at", "has_strategy_section", "head_commit", "id", "message", "number", "origin",
    "published_at", "published_at_iso", "run_id", "subject", "tag", "tickets",
  ]);
  assert.strictEqual(clean.subject.length, 500);
  assert.strictEqual(clean.message.length, 10_000);
  assert.strictEqual(clean.actor.length, 100);
  assert.deepStrictEqual(clean.changes, { created: 1, updated: 2, deleted_files: 0, deleted_folders: 0 });
  // Sans source ni deploymentId, l'entrée reste une publication du workflow.
  assert.strictEqual(originOf(clean), "workflow");
  // Champs facultatifs mal formés : écartés, l'entrée reste.
  const odd = cleanEntry({
    account: "Kassbi", id: "aaaaaaa", commit: A, published_at: 100, origin: "hq", number: -3, run_id: "12", tag: "v1",
    head_commit: "abc", tickets: [1, "2"], changes: { created: 1 },
  });
  assert.deepStrictEqual(Object.keys(odd).sort(), ["account", "commit", "id", "published_at"]);
  assert.strictEqual(originOf(odd), "workflow");
  // Champs obligatoires : compte sans « / », id, commit, date.
  for (const bad of [{ ...forged, account: "a/b" }, { ...forged, id: "x/y" }, { ...forged, commit: "zz" }, { ...forged, published_at: -1 }]) {
    assert.strictEqual(cleanEntry(bad), null);
  }
});

test("import : id du document propre à l'éleveur, sans préfixe forgeable ni collision (correctif)", () => {
  const p = pub({ account: "Kassbi", commit: A, published_at: 100 });
  assert.match(importId("u1", p), /^imp-u1-[0-9a-f]{64}$/);
  // Avant : `Kassbi-aaaaaaa-100` pour tous les éleveurs ; un autre éleveur écrasait le document du premier.
  assert.notStrictEqual(importId("u1", p), importId("u2", p));
  // Un compte nommé comme un préfixe de HQ ne produit pas un id `hq-…`.
  assert.match(importId("u1", { ...p, account: "hq" }), /^imp-/);
});

test("publications.json trop long : les plus récentes gardées, le reste compté (correctif)", () => {
  const raw = [5, 1, 4, 2, 3].map((t) => pub({ account: "Kassbi", commit: A, published_at: t }));
  const { entries, dropped } = fileEntries(raw, null, 3);
  assert.deepStrictEqual(entries.map((e) => e.published_at), [3, 4, 5]);
  assert.strictEqual(dropped, 2);
  assert.strictEqual(fileEntries(raw, null).dropped, 0);
  assert.ok(MAX_ENTRIES >= 1000);
});
