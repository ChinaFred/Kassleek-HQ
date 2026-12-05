const { test } = require("node:test");
const assert = require("node:assert");
const { versionOf } = require("../lib/github.js");

const pubs = [
  { commit: "2313b85", number: 1, at: 100 },
  { commit: "4dde5ee", number: 2, at: 200 },
];

test("une publication donne son numéro", () => {
  assert.strictEqual(versionOf(pubs, "4dde5ee83ec71829909e2a4c2798d212aaf8535b"), 2);
});

test("un commit sans publication garde la version en place à cette date", () => {
  assert.strictEqual(versionOf(pubs, "a5f1621", 250), 2);
  assert.strictEqual(versionOf(pubs, "a5f1621", 150), 1);
});

test("sans date ni publication, pas de numéro", () => {
  assert.strictEqual(versionOf(pubs, "a5f1621"), null);
  assert.strictEqual(versionOf(pubs, "a5f1621", 50), null);
  assert.strictEqual(versionOf([], "a5f1621", 300), null);
});

test("première phrase du commentaire d'une IA de test", () => {
  const { firstDocSentence } = require("../lib/github.js");
  assert.strictEqual(
    firstDocSentence("// @version:5.8\n/**\n * Fonce sur l'ennemi et frappe fort. Ne se soigne presque pas.\n */\nconst x = 1"),
    "Fonce sur l'ennemi et frappe fort.",
  );
  assert.strictEqual(firstDocSentence("const x = 1"), "");
});
