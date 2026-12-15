const test = require("node:test");
const assert = require("node:assert");
const { rowOf, oursIn, nextPage, generalOf } = require("../lib/aiTournamentResults");

const line = (farmer, position, extra = {}) => ({ farmer, name: "x", fights: 200, wins: 146, draws: 1, losses: 53, score: 0.7325, talent: 1630, position, ai: null, ops: 12, kills: null, ...extra });

test("rowOf : champs gardés, ligne sans fermier ou sans rang écartée", () => {
  assert.deepStrictEqual(rowOf(line(17875, 9, { ai: "Kassbi_Book" })), { farmerId: 17875, position: 9, fights: 200, wins: 146, draws: 1, losses: 53, score: 0.7325, talent: 1630, ops: 12, ai: "Kassbi_Book" });
  assert.strictEqual(rowOf(null), null);
  assert.strictEqual(rowOf({ farmer: 1 }), null);
  assert.strictEqual(rowOf({ farmer: "1", position: 3 }), null);
});

test("oursIn : nos comptes dans la page ou dans `me`, pas les autres", () => {
  const ours = new Set([17875, 98285]);
  const found = oursIn({ results: [line(1, 1), line(17875, 9), line(98285, 11)], me: null }, ours);
  assert.deepStrictEqual([...found.keys()], [17875, 98285]);
  assert.strictEqual(oursIn({ results: [line(1, 1)], me: line(98285, 40) }, ours).get(98285).position, 40);
  assert.strictEqual(oursIn({ error: "x" }, ours).size, 0);
});

test("nextPage : arrêt quand tout est trouvé, sur page courte ou au total", () => {
  const full = { results: Array.from({ length: 20 }, (_, i) => line(i + 1, i + 1)), total: 161 };
  assert.strictEqual(nextPage(1, full, 1), true);
  assert.strictEqual(nextPage(1, full, 0), false);
  assert.strictEqual(nextPage(9, { results: [line(1, 161)], total: 161 }, 1), false);
  assert.strictEqual(nextPage(2, { ...full, total: 40 }, 1), false);
  assert.strictEqual(nextPage(20, full, 1), false);
});

test("generalOf : ligne de Leek Wars (manches 0 à 5 renumérotées 1 à 6), sinon points recalculés sans rang", () => {
  const general = { results: [{ farmer: 41108, position: 1, total: 981, wins: 5, points: { 0: 161, 1: 157 }, places: { 0: 1, 1: 6 }, ai: "main" }], me: null };
  assert.deepStrictEqual(generalOf(general, 41108, {}), { position: 1, total: 981, wins: 5, places: { 1: 1, 2: 6 }, points: { 1: 161, 2: 157 }, computed: false, ai: "main" });
  // 1er sur 161 = 161 points, 7e = 155 (lignes publiées de la semaine du 7 déc.).
  assert.deepStrictEqual(generalOf(general, 98285, { 1: { position: 11, participants: 161 }, 3: { position: 1, participants: 165 } }),
    { position: null, total: 151 + 165, wins: 1, places: { 1: 11, 3: 1 }, points: { 1: 151, 3: 165 }, computed: true, ai: null });
  assert.strictEqual(generalOf(general, 98285, {}), null);
});
