const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const { REPORT_VERSION } = require("../lib/fightReport.js");
const { needsReport, parseFightIds, reportState, reservation, logsGoneFor, LeekWarsGate, BatchStop, MAX_IDS, DAILY_FIGHTS, DETAIL_RETRY_MS } = require("../lib/reportBatch.js");
const { analyzeDoc } = require("../lib/analysis.js");
const { INDICATORS_VERSION } = require("../lib/indicators.js");

// Cas partagés avec l'app (`test/stats_test.dart`) : logique dupliquée.
const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/report-todo.json"), "utf8"));

test("fixture : version du rapport identique des deux côtés", () => {
  assert.strictEqual(fixture.versionRapport, REPORT_VERSION);
});

test("fixture : journal à analyser", () => {
  for (const c of fixture.cas) assert.strictEqual(needsReport(c.combat), c.attendu, c.cas);
});

test("liste d'ids : dédoublonnée, validée, plafonnée", () => {
  assert.deepStrictEqual(parseFightIds([3, 1, 3]), [3, 1]);
  assert.throws(() => parseFightIds([]), /Aucun combat/);
  assert.throws(() => parseFightIds("1,2"), /Aucun combat/);
  assert.throws(() => parseFightIds([1, "2"]), /invalide/);
  assert.throws(() => parseFightIds([1, 0]), /invalide/);
  assert.throws(() => parseFightIds([1.5]), /invalide/);
  assert.strictEqual(parseFightIds(Array.from({ length: MAX_IDS }, (_, i) => i + 1)).length, MAX_IDS);
  assert.throws(() => parseFightIds(Array.from({ length: MAX_IDS + 1 }, (_, i) => i + 1)), /au plus/);
});

test("sort d'un combat dans le lot", () => {
  const now = 1_000_000_000_000;
  const hour = 3_600_000;
  const base = { ownerUid: "u", status: "done", context: 2 };
  const at = (ms) => ({ toMillis: () => ms });
  assert.strictEqual(reportState(null, "u", now, hour), "refuse");
  assert.strictEqual(reportState({ ...base, ownerUid: "v" }, "u", now, hour), "refuse");
  assert.strictEqual(reportState({ ...base, status: "running" }, "u", now, hour), "refuse");
  assert.strictEqual(reportState({ ...base, context: 0 }, "u", now, hour), "refuse");
  assert.strictEqual(reportState({ ...base, fightReport: { version: REPORT_VERSION } }, "u", now, hour), "a-jour");
  assert.strictEqual(reportState({ ...base, fightReportUnavailable: at(1) }, "u", now, hour), "indisponible");
  assert.strictEqual(reportState({ ...base, fightReportFailedAt: at(now - 60_000) }, "u", now, hour), "recent");
  assert.strictEqual(reportState({ ...base, fightReportFailedAt: at(now - 2 * hour) }, "u", now, hour), "a-faire");
  assert.strictEqual(reportState({ ...base, fightReport: { version: REPORT_VERSION - 1 } }, "u", now, hour), "a-faire");
  // Détail illisible il y a moins de 24 h : pas retenté en lot.
  assert.strictEqual(reportState({ ...base, indicatorsFailedAt: at(now - 2 * hour) }, "u", now, hour), "recent");
  assert.strictEqual(reportState({ ...base, indicatorsFailedAt: at(now - DETAIL_RETRY_MS - 1) }, "u", now, hour), "a-faire");
});

test("plafond du jour : réservation", () => {
  assert.strictEqual(reservation(0, DAILY_FIGHTS, 200), 200);
  assert.strictEqual(reservation(DAILY_FIGHTS - 50, DAILY_FIGHTS, 200), 50);
  assert.strictEqual(reservation(DAILY_FIGHTS, DAILY_FIGHTS, 200), 0);
  assert.strictEqual(reservation(DAILY_FIGHTS + 10, DAILY_FIGHTS, 200), 0);
  assert.strictEqual(reservation(NaN, DAILY_FIGHTS, 200), 0);
});

test("journal plus disponible : refus 404/410 (pas 403) d'un combat de plus de 10 minutes", () => {
  assert.strictEqual(logsGoneFor(404, 86_400), true);
  assert.strictEqual(logsGoneFor(410, 86_400), true);
  assert.strictEqual(logsGoneFor(403, 86_400), false);
  assert.strictEqual(logsGoneFor(404, 60), false);
  assert.strictEqual(logsGoneFor(401, 86_400), false);
  assert.strictEqual(logsGoneFor(500, 86_400), false);
  assert.strictEqual(logsGoneFor(null, 86_400), false);
});

test("garde Leek Wars : un combat compte une fois, plafond, budget, annulation", () => {
  let t = 0;
  const gate = new LeekWarsGate(2, 100, () => t);
  const a = gate.forFight();
  a.before();
  a.before();
  assert.strictEqual(gate.spent, 1);
  const b = gate.forFight();
  b.before();
  assert.throws(() => gate.forFight().before(), (e) => e instanceof BatchStop && e.reason === "plafond");
  t = 100;
  assert.throws(() => b.before(), (e) => e instanceof BatchStop && e.reason === "budget");
  b.cancel();
  b.cancel();
  assert.strictEqual(gate.spent, 1);
  assert.strictEqual(gate.unused, 1);
});

/** Combat Firestore factice : compte les écritures. */
function fakeDoc(fields) {
  const writes = [];
  return { writes, d: { id: "42", exists: true, get: (k) => fields[k], data: () => fields, ref: { update: async (v) => writes.push(v) } } };
}

test("budget dépassé avant la lecture du détail : aucune écriture, réservation rendue", async () => {
  const { writes, d } = fakeDoc({ ownerUid: "u", status: "done", farmerId: 7 });
  const gate = new LeekWarsGate(5, 100, () => 100);
  const guard = gate.forFight();
  await assert.rejects(analyzeDoc("u", d, { beforeLeekWars: guard.before, load: async () => null }),
    (e) => e instanceof BatchStop && e.reason === "budget");
  guard.cancel();
  assert.deepStrictEqual(writes, []);
  assert.strictEqual(gate.unused, 5);
});

test("budget dépassé avant la lecture du journal : aucune écriture, réservation rendue", async () => {
  const { writes, d } = fakeDoc({ ownerUid: "u", status: "done", farmerId: 7, usNames: ["K"], indicators: { version: INDICATORS_VERSION } });
  const gate = new LeekWarsGate(5, 100, () => 100);
  const guard = gate.forFight();
  const load = async () => ({ fight: { id: 42, date: 1, data: {} }, logs: {} });
  await assert.rejects(analyzeDoc("u", d, { beforeLeekWars: guard.before, load }), (e) => e instanceof BatchStop);
  guard.cancel();
  assert.deepStrictEqual(writes, []);
  assert.strictEqual(gate.unused, 5);
});
