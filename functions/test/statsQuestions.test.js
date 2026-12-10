const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const {
  maxUsesPerTurn, pctOfMax, damagePerTP, leekItemUsage, reportAggregate, checkQuestionInput, cleanAnswer, fitContext,
} = require("../lib/statsQuestions.js");
const { cutCounts } = require("../lib/cuts.js");

// Cas partagés avec l'app (test/questions_test.dart) : logique dupliquée.
const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/stats-questions.json"), "utf8"));

test("fixture : maximum d'usages par tour", () => {
  for (const c of fixture.maxParTour) {
    const got = maxUsesPerTurn(c.item, c.tp);
    if (c.attendu == null) assert.strictEqual(got, null, c.cas);
    else assert.ok(Math.abs(got - c.attendu) < 0.001, `${c.cas} : ${got}`);
  }
});

test("fixture : dégâts par PT", () => {
  for (const c of fixture.degatsParPT) assert.strictEqual(damagePerTP(c.item, c.stats), c.attendu, c.cas);
});

test("fixture : usages par objet sur les tours où il est équipé", () => {
  const u = leekItemUsage(fixture.usage.combats, fixture.usage.poireau);
  assert.deepStrictEqual(u, fixture.usage.attendu);
});

test("% du maximum : arrondi, null sans donnée", () => {
  assert.strictEqual(pctOfMax(0.31, 1), 31);
  assert.strictEqual(pctOfMax(0.25, 1 / 3), 75);
  assert.strictEqual(pctOfMax(null, 1), null);
  assert.strictEqual(pctOfMax(0.5, null), null);
});

test("comptes de coupures d'un rapport (cas partagés avec l'app)", () => {
  for (const c of fixture.comptesCoupures) assert.deepStrictEqual(cutCounts(c.rapport, c.poireau), c.attendu, c.cas);
});

test("rapports : recherches écourtées, coupures du jeu, ancien total, PT perdus par tour", () => {
  const fights = [
    {
      fightReport: {
        searchCuts: [{ who: "A", count: 2 }, { who: "Bulbe (bulbe de A)", count: 1 }, { who: "B", count: 5 }],
        gameCuts: [{ who: "A", turn: 2 }],
        entities: [{ name: "A", summonOf: null, turns: [{ tpUsed: 8, tpMax: 10 }, { tpUsed: 10, tpMax: 10 }] }],
      },
    },
    { fightReport: { cuts: [{ who: "A", count: 2 }], interruptions: [{ who: "A", count: 1 }] } },
    { fightReport: null },
    // Résumé rangé dans le combat (rapport complet dans fightReports).
    { fightReport: { version: 3, searchCuts: [{ who: "A", count: 1 }], gameCuts: [], tp: [{ who: "A", turns: 2, tpLost: 4 }, { who: "B", turns: 9, tpLost: 9 }] } },
  ];
  const r = reportAggregate(fights, "A");
  assert.strictEqual(r.combatsRapportes, 3);
  assert.deepStrictEqual([r.recherchesEcourtees, r.coupuresDuJeu, r.coupuresNonDistinguees], [4, 1, 3]);
  assert.strictEqual(r.toursAvecPT, 4);
  assert.strictEqual(r.ptPerdusParTour, 1.5);
  assert.match(r.toursHorsDePortee, /non fourni/);
});

test("entrée : nouveau fil, fil existant, refus", () => {
  const ok = { scope: "Kassbi", filtres: { type: "solo", periode: "30 jours" }, series: { combats: 3 }, leekNames: ["Kassbi"], question: " Pourquoi ? " };
  const r = checkQuestionInput(ok);
  assert.strictEqual(r.ok, true);
  assert.strictEqual(r.threadId, null);
  assert.strictEqual(r.question, "Pourquoi ?");
  assert.deepStrictEqual(r.leekNames, ["Kassbi"]);
  // Fil existant : le reste n'est pas exigé.
  assert.deepStrictEqual(checkQuestionInput({ threadId: "abcdefghij12", question: "Et alors ?" }), { ok: true, threadId: "abcdefghij12", question: "Et alors ?" });
  assert.match(checkQuestionInput({ ...ok, question: "" }).error, /vide/);
  assert.match(checkQuestionInput({ ...ok, question: "x".repeat(1001) }).error, /trop longue/);
  assert.match(checkQuestionInput({ ...ok, threadId: "../x" }).error, /Fil inconnu/);
  assert.match(checkQuestionInput({ ...ok, leekNames: [] }).error, /Poireaux/);
  assert.match(checkQuestionInput({ ...ok, leekNames: Array.from({ length: 9 }, (_, i) => `P${i}`) }).error, /Poireaux/);
  assert.match(checkQuestionInput({ ...ok, leekNames: [""] }).error, /invalide/);
  assert.strictEqual(checkQuestionInput({ ...ok, filtres: { type: "battle royale", periode: "tout" } }).ok, false);
  // Sorte et version du fil : `kind` l'emporte sur le filtre `type` ; « tous » : toutes les sortes.
  assert.strictEqual(checkQuestionInput(ok).kind, "solo");
  assert.strictEqual(checkQuestionInput({ ...ok, filtres: { type: "fermier", periode: "tout" } }).kind, "farmer");
  assert.strictEqual(checkQuestionInput({ ...ok, filtres: { type: "tous", periode: "tout" } }).kind, null);
  assert.strictEqual(checkQuestionInput({ ...ok, kind: "team" }).kind, "team");
  assert.strictEqual(checkQuestionInput({ ...ok, kind: "royale" }).ok, false);
  assert.strictEqual(checkQuestionInput({ ...ok, version: "38834d2" }).version, "38834d2");
  assert.strictEqual(checkQuestionInput(ok).version, null);
  assert.strictEqual(checkQuestionInput({ ...ok, version: "pas un commit" }).ok, false);
  assert.deepStrictEqual(checkQuestionInput({ ...ok, leekNames: ["A", "A"] }).leekNames, ["A"]);
});

test("réponse : bornée et nettoyée", () => {
  const out = cleanAnswer({
    verdict: "peut-être",
    reponse: "r".repeat(700),
    faits: [...Array.from({ length: 8 }, (_, i) => ({ texte: `F${i}`, chiffre: "31 %", n: 42 })), { texte: "", chiffre: "x", n: 1 }],
    limites: ["a", "", "b", "c", "d", "e"],
    suites: [
      { type: "pirater", libelle: "x", detail: "" },
      { type: "ticket-ia", libelle: "Ticket", detail: "Texte" },
      { type: "equipement", libelle: "", detail: "" },
      { type: "analyse-combats", libelle: "Revoir", detail: "" },
    ],
  });
  assert.strictEqual(out.verdict, "donnees-insuffisantes");
  assert.strictEqual(out.reponse.length, 600);
  assert.strictEqual(out.faits.length, 6);
  assert.deepStrictEqual(out.faits[0], { texte: "F0", chiffre: "31 %", n: 42 });
  assert.deepStrictEqual(out.limites, ["a", "b", "c", "d"]);
  assert.deepStrictEqual(out.suites.map((s) => s.type), ["ticket-ia", "analyse-combats"]);
  assert.strictEqual(cleanAnswer({ verdict: "oui", faits: [{ texte: "t", chiffre: "c", n: -3 }] }).faits[0].n, null);
  assert.deepStrictEqual(cleanAnswer(null), { verdict: "donnees-insuffisantes", reponse: "", faits: [], limites: [], suites: [] });
});

test("contexte : tronqué proprement et signalé", () => {
  const small = { perimetre: {}, poireaux: [{ a: 1 }], cartes: { x: 1 } };
  assert.strictEqual(fitContext(small, 1000), JSON.stringify(small));
  const big = { perimetre: {}, poireaux: [{ a: "x".repeat(300) }, { a: "y".repeat(300) }], cartes: { x: "z".repeat(300) } };
  const one = JSON.parse(fitContext(big, 850));
  assert.strictEqual(one.cartes, undefined);
  assert.strictEqual(one.poireaux.length, 2);
  assert.match(one.troncature, /résumé des cartes retiré/);
  const cut = JSON.parse(fitContext(big, 600));
  assert.strictEqual(cut.poireaux.length, 1);
  assert.match(cut.troncature, /1 poireau\(x\) retiré/);
  assert.strictEqual(fitContext(big, 50), null);
});
