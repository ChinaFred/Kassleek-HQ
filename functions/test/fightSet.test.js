/*
 * Sélection et décompte des combats (`src/fightSet.ts`).
 *
 * Cas partagés avec l'app : `fixtures/tally-cases.json` = { _doc, cas: [{ cas, combats, attendu }] }.
 * - `combats` : résumés de combats tels que rangés dans `fights/{id}` (champs utiles seulement) :
 *   `type` (0 solo, 1 fermier, 2 équipe), `result` ("win" | "draw" | "loss" | null ou absent = inconnu),
 *   `us` / `them` : listes de poireaux `{ talent }` (talent avant le combat, null si inconnu),
 *   `usFarmerTalent` / `themFarmerTalent` : talent des fermiers avant un combat fermier (null ou absent en défi).
 * - `attendu` : `wins`, `draws`, `losses` (résultats connus, talent connu ou non) ; `unknown` (résultat inconnu, hors de
 *   tout le reste) ; `rated` (résultat connu et talents des deux camps connus) ; `score` (somme des scores sur `rated` :
 *   victoire 1, nul ½) ; `expected` (somme des scores attendus Elo sur `rated`, arrondie à 4 décimales : comparer à 1e-4).
 * Talents d'un combat : ceux des fermiers pour un combat fermier (jamais la moyenne des poireaux), sinon la moyenne des
 * talents connus des poireaux de chaque camp. Score attendu : 1 / (1 + 10^((eux − nous) / 400)).
 */
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const { tally, kindOf, rejectReason, talentsOf, farmerTalentsOf, ourSide } = require("../lib/fightSet.js");
const { summarizeFight } = require("../lib/fights.js");

const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/tally-cases.json"), "utf8"));

test("fixture : V/N/D, résultats inconnus et écart au talent", () => {
  for (const c of fixture.cas) {
    const t = tally(c.combats);
    const a = c.attendu;
    assert.deepStrictEqual(
      { wins: t.wins, draws: t.draws, losses: t.losses, unknown: t.unknown, rated: t.rated },
      { wins: a.wins, draws: a.draws, losses: a.losses, unknown: a.unknown, rated: a.rated }, c.cas,
    );
    assert.strictEqual(t.n, a.wins + a.draws + a.losses, c.cas);
    assert.ok(Math.abs(t.score - a.score) < 1e-4, `${c.cas} : score ${t.score}`);
    assert.ok(Math.abs(t.expected - a.expected) < 1e-4, `${c.cas} : attendu ${t.expected}`);
  }
});

test("sorte d'un combat : 0 solo, 1 fermier, 2 équipe, sinon null", () => {
  assert.deepStrictEqual([0, 1, 2, 3, undefined].map((type) => kindOf({ type })), ["solo", "farmer", "team", null, null]);
});

test("talents : fermiers pour un combat fermier, moyenne des poireaux sinon", () => {
  assert.deepStrictEqual(talentsOf({ type: 1, usFarmerTalent: 10, themFarmerTalent: 20, us: [{ talent: 1 }], them: [{ talent: 2 }] }), { us: 10, them: 20 });
  assert.strictEqual(talentsOf({ type: 1, us: [{ talent: 1 }], them: [{ talent: 2 }] }), null);
  assert.deepStrictEqual(talentsOf({ type: 2, us: [{ talent: 1 }, { talent: 3 }], them: [{ talent: 2 }] }), { us: 2, them: 2 });
});

test("sélection : exclusions nommées et périmètre", () => {
  const f = { status: "done", context: 2, type: 0, date: 100, them: [{ name: "X" }], aiVersion: { commit: "abc1234" } };
  assert.strictEqual(rejectReason(f, {}), null);
  assert.strictEqual(rejectReason({ ...f, status: "pending" }, {}), "not-done");
  assert.strictEqual(rejectReason({ ...f, context: 0 }, {}), "test");
  assert.strictEqual(rejectReason({ ...f, context: 0 }, { withTests: true }), null);
  assert.strictEqual(rejectReason({ ...f, type: 3 }, {}), null); // battle royale gardée par défaut (« Tous »)
  assert.strictEqual(rejectReason({ ...f, type: 3 }, { withoutBattleRoyale: true }), "battle-royale");
  assert.strictEqual(rejectReason(f, { notAgainst: ["X"] }), "against-own");
  assert.strictEqual(rejectReason(f, { kind: "farmer" }), "kind");
  assert.strictEqual(rejectReason({ ...f, type: 1 }, { kind: "farmer" }), null);
  assert.strictEqual(rejectReason(f, { versionCommit: "def5678" }), "version");
  assert.strictEqual(rejectReason({ ...f, aiVersion: null }, { versionCommit: "inconnue" }), null);
  assert.strictEqual(rejectReason(f, { since: 101 }), "since");
});

test("sélection : un défi (contexte 1, rejeu en défi compris) n'est pas compté comme un combat classé", () => {
  const defi = { status: "done", context: 1, type: 0, date: 100, them: [], replayOf: 55193168 };
  assert.strictEqual(rejectReason(defi, {}), "challenge");
  assert.strictEqual(rejectReason(defi, { withChallenges: true }), null);
  assert.strictEqual(rejectReason({ ...defi, context: 3 }, {}), null); // tournoi : gardé
});

test("talents des fermiers : rangés depuis report.farmer1/farmer2 selon notre camp, null en défi", () => {
  const classe = {
    id: 9, type: 1, context: 2, winner: 2, date: 1,
    farmers1: { 11: { id: 11 } }, farmers2: { 22: { id: 22 } },
    leeks1: [{ id: 1, name: "A", farmer: 11 }], leeks2: [{ id: 2, name: "B", farmer: 22 }],
    report: { farmer1: { id: 11, talent: 1500, talent_gain: -5 }, farmer2: { id: 22, talent: 1300, talent_gain: 5 } },
  };
  const s = summarizeFight(classe, new Set([22]));
  assert.deepStrictEqual([s.result, s.usFarmerTalent, s.themFarmerTalent], ["win", 1300, 1500]);
  const defi = { ...classe, context: 1, report: { duration: 3 } };
  assert.deepStrictEqual(farmerTalentsOf(defi, 2), { usFarmerTalent: null, themFarmerTalent: null });
  // Combat solo : pas de champ fermier.
  assert.strictEqual("usFarmerTalent" in summarizeFight({ ...classe, type: 0 }, new Set([22])), false);
  // Remplissage d'un combat déjà rangé : camp retrouvé par nos poireaux du résumé.
  assert.strictEqual(ourSide(classe, [{ id: 2 }]), 2);
  assert.strictEqual(ourSide(classe, []), null);
});

test("résumé : XP, bonus de talent et multiplicateur lus dans le rapport ; null sans rapport", () => {
  const { withXp } = require("../lib/fights.js");
  const f = {
    id: 9, type: 0, context: 2, winner: 2, farmers1: { 11: {} }, farmers2: { 22: {} },
    leeks1: [{ id: 1, name: "A", farmer: 11, level: 99 }], leeks2: [{ id: 2, name: "B", farmer: 22, level: 102 }],
    report: { duration: 18, bonus: 1, leeks1: [{ id: 1, name: "A", talent: 600, talent_gain: -14, xp: 326, tb: 193, td: 279, dead: true, xp_locked: false }],
      leeks2: [{ id: 2, name: "B", talent: 690, talent_gain: 14, xp: 1806, tb: 233, td: 399, dead: false, xp_locked: false }] },
  };
  const s = summarizeFight(f, new Set([22]));
  assert.strictEqual(s.xpBonus, 1);
  assert.deepStrictEqual([s.us[0].xp, s.us[0].talentBonus, s.us[0].talentGain, s.us[0].dead, s.us[0].xpLocked], [1806, 233, 14, false, false]);
  assert.deepStrictEqual([s.them[0].xp, s.them[0].talentBonus, s.them[0].dead], [326, 193, true]);
  // Rapport réduit (combat ancien) : champs présents et nuls, jamais undefined (Firestore le refuse).
  const vide = summarizeFight({ ...f, report: { duration: 3 } }, new Set([22]));
  assert.deepStrictEqual([vide.xpBonus, vide.us[0].xp, vide.us[0].talentBonus, vide.us[0].dead], [null, null, null, null]);
  // Reprise d'un résumé déjà rangé : les autres champs du poireau restent.
  assert.deepStrictEqual(withXp([{ id: 2, name: "B", talent: 690 }], f)[0], { id: 2, name: "B", talent: 690, xp: 1806, talentBonus: 233, talentGain: 14, dead: false, xpLocked: false });
});
