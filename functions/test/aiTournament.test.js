const test = require("node:test");
const assert = require("node:assert");
const { entriesOf, resultOf, opponentOf, roundsOf, modeName } = require("../lib/aiTournament");

test("entriesOf : liste nue ou {fights}, sans doublon ni entrée sans id", () => {
  assert.deepStrictEqual(entriesOf({ fights: [{ id: 5 }, { id: 5 }, { id: 0 }, null, { id: 7 }] }).map((e) => e.id), [5, 7]);
  assert.deepStrictEqual(entriesOf([{ id: 3 }]).map((e) => e.id), [3]);
  assert.deepStrictEqual(entriesOf({ error: "wrong_token" }), []);
});

test("resultOf : résultat de Leek Wars, sinon vainqueur et camp", () => {
  assert.strictEqual(resultOf({ result: "defeat" }, 1), "loss");
  assert.strictEqual(resultOf({ result: "win" }, 1), "win");
  assert.strictEqual(resultOf({ farmer1: 9, farmer2: 1, winner: 2 }, 1), "win");
  assert.strictEqual(resultOf({ farmer1: 9, farmer2: 1, winner: 1 }, 1), "loss");
  assert.strictEqual(resultOf({ farmer1: 9, farmer2: 1, winner: 0 }, 1), "draw");
  assert.strictEqual(resultOf({ farmer1: 9, farmer2: 8, winner: 1 }, 1), null);
});

test("opponentOf et roundsOf", () => {
  assert.strictEqual(opponentOf({ farmer1: 1, farmer2: 9, farmer1_name: "Nous", farmer2_name: "Jace" }, 1), "Jace");
  assert.strictEqual(opponentOf({ farmer1: -1, farmer2: -1 }, 1), null);
  const [r] = roundsOf({ tournaments: [{ id: 19, round: 1, mode: 2, week: "2026-12-07", ranked: 4, night_times: { 1: 10, 2: 20, 3: 30, 4: 40 } }, { id: "x" }] });
  assert.deepStrictEqual(r, { id: 19, round: 1, mode: 2, week: "2026-12-07", ranked: 4, nights: { 1: 10, 2: 20, 3: 30, 4: 40 } });
  assert.strictEqual(modeName(2), "Éleveur");
});
