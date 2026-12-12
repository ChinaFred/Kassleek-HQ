// Nos propres poireaux, comptes et équipes ne sont jamais tirés comme adversaires.
const test = require("node:test");
const assert = require("node:assert/strict");
const { withoutOurs } = require("../lib/fights.js");

const ours = { leeks: new Set([103947, 136559, 136779, 20259, 21994, 69058]), farmers: new Set([98285, 17875]), teams: new Set([12]) };
const ids = (l) => l.map((o) => o.id);

test("solo : nos poireaux des deux comptes sont écartés, les autres restent", () => {
  assert.deepEqual(ids(withoutOurs([{ id: 21994 }, { id: 38580 }, { id: 136559 }, { id: 127002 }], "solo", ours)), [38580, 127002]);
});

test("fermier : nos comptes sont écartés ; un fermier dont l'id vaut celui d'un de nos poireaux reste", () => {
  assert.deepEqual(ids(withoutOurs([{ id: 17875 }, { id: 100881 }, { id: 21994 }], "farmer", ours)), [100881, 21994]);
});

test("équipe : composition de notre équipe écartée", () => {
  assert.deepEqual(ids(withoutOurs([{ id: 1, team_id: 12 }, { id: 2, team_id: 30 }], "team", ours)), [2]);
});

test("tous à nous : liste vide", () => {
  assert.deepEqual(withoutOurs([{ id: 20259 }], "solo", ours), []);
});
