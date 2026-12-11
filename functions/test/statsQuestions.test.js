const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const {
  maxUsesPerTurn, pctOfMax, damagePerTP, checkQuestionInput, cleanAnswer, fitContext, addDay, emptyTotals, leekEntry, dataWarnings,
  repriseOf, noTotalsError,
} = require("../lib/statsQuestions.js");
const { dirtyQuery } = require("../lib/statsDaysStore.js");
const { counts, dayKey, firstDay, SCHEMA } = require("../lib/statsDays.js");
const { kindOf, versionKey } = require("../lib/fightSet.js");
const { cutCounts } = require("../lib/cuts.js");
const { leekItemUsage, reportAggregate, totalsFromFights } = require("./statsQuestionsReference.js");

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
  // Les combats rangent le commit sur 7 caractères : une autre longueur (hors commit complet) ne désignerait aucun groupe.
  assert.strictEqual(checkQuestionInput({ ...ok, version: "38834d2a" }).ok, false);
  assert.strictEqual(checkQuestionInput({ ...ok, version: "a".repeat(40) }).ok, true);
  assert.strictEqual(checkQuestionInput({ ...ok, version: "inconnue" }).ok, true);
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

// Totaux des poireaux sur les documents du jour (étape 4) : comparés à l'ancien calcul sur la liste des combats
// (`statsQuestionsReference.js`), fixtures des totaux par jour (`statsDays.test.js`).
const fightsFx = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/stats-fights.json"), "utf8"));
const daysFx = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/stats-days.json"), "utf8"));
const nos = fightsFx.comptes.flatMap((c) => c.poireaux).sort();
const namesOf = (f) => (f.us ?? []).map((x) => x?.name);
/** 2026-12-09 à 13 h à Paris : dernier jour de la fixture. */
const NOW = Date.UTC(2026, 11, 9, 12);

/** Totaux des poireaux `nos` sur les documents du jour à partir de `debut` (null : tous). */
function fromDays(debut, kind, version) {
  const totals = new Map(nos.map((n) => [n, emptyTotals()]));
  for (const [jour, d] of Object.entries(daysFx.jours)) {
    if (debut != null && jour < debut) continue;
    assert.strictEqual(addDay(totals, { ...d, jour, schema: daysFx.schema }, kind, version), true);
  }
  return totals;
}
/** Combats d'un poireau retenus par l'ancien `selectFights` sur la même période, par date croissante. */
const fightsOf = (leek, debut, kind, version) => fightsFx.combats.filter((f) => counts(f) && namesOf(f).includes(leek)
  && (kind == null || kindOf(f) === kind) && (version == null || versionKey(f.aiVersion) === version)
  && (debut == null || dayKey(f.date) >= debut)).sort((a, b) => a.date - b.date || a.id - b.id);

const close = (a, b, where) => assert.ok(Math.abs(a - b) <= 1e-9 * Math.max(1, Math.abs(a)), `${where} : ${a} ≠ ${b}`);
function sameNumbers(a, b, where) {
  if (typeof a === "number") return close(a, b, where);
  if (a && typeof a === "object") {
    assert.deepStrictEqual(Object.keys(a).sort(), Object.keys(b).sort(), where);
    return Object.keys(a).forEach((k) => sameNumbers(a[k], b[k], `${where}.${k}`));
  }
  assert.deepStrictEqual(a, b, where);
}

/** Fiche de poireau et catalogue fictifs : objets du dernier combat équipé, coûts et recharges inventés. */
function leekDoc(leek) {
  const eq = [...fightsFx.combats].filter((f) => counts(f)).sort((a, b) => b.date - a.date)
    .map((f) => f.us.find((x) => x.name === leek)?.equipment).find((e) => e?.weapons?.length);
  return {
    name: leek, level: 100, talent: 1200, stats: { tp: 14, strength: 200 },
    weapons: (eq?.weapons ?? []).map((t) => ({ template: t })), chips: (eq?.chips ?? []).map((t) => ({ template: t })),
  };
}
const catalog = {};
for (const f of fightsFx.combats) {
  for (const l of f.indicators?.leeks ?? []) for (const k of Object.keys(l.uses ?? {})) {
    catalog[k] ??= { name: k, kind: k.split("_")[0], cost: 2 + (k.length % 4), cooldown: k.startsWith("chip") ? k.length % 3 : 0, effects: [] };
  }
}

const KINDS = [null, "solo", "farmer", "team"];
const VERSIONS = [null, "a1b2c3d", "e4f5a6b", "inconnue"];
const PERIODS = [null, 0, 1, 3];

test("période : aujourd'hui et les N jours civils pleins de Paris (cas de l'app, premierJour)", () => {
  assert.strictEqual(firstDay(Date.UTC(2026, 11, 9, 20), 2), "2026-12-07");
  // 23 h 30 UTC le 9 : déjà le 10 à Paris.
  assert.strictEqual(firstDay(Date.UTC(2026, 11, 9, 23, 30), 30), "2026-11-10");
  assert.strictEqual(firstDay(Date.UTC(2027, 0, 2, 12), 90), "2026-10-04");
  assert.strictEqual(firstDay(Date.UTC(2026, 2, 1, 12), 1), "2026-02-28");
  assert.strictEqual(firstDay(NOW, 0), "2026-12-09");
});

test("totaux des poireaux sur les documents du jour = ancien calcul sur la liste des combats", () => {
  let checked = 0, leeks = 0;
  for (const days of PERIODS) {
    const debut = days == null ? null : firstDay(NOW, days);
    for (const kind of KINDS) {
      for (const version of VERSIONS) {
        const totals = fromDays(debut, kind, version);
        for (const leek of nos) {
          const where = `${days ?? "tout"} j · ${kind ?? "toutes"} · ${version ?? "toutes"} · ${leek}`;
          const rows = fightsOf(leek, debut, kind, version);
          const ref = totalsFromFights(rows, leek);
          sameNumbers(totals.get(leek), ref, where);
          const doc = leekDoc(leek);
          assert.deepStrictEqual(leekEntry(leek, doc, totals.get(leek), catalog, {}), leekEntry(leek, doc, ref, catalog, {}), where);
          checked += rows.length;
          if (rows.length) leeks++;
        }
      }
    }
  }
  assert.ok(checked > 2000 && leeks > 150, `${checked} combats, ${leeks} poireaux non vides`);
});

test("écart assumé : tours sous les PT max suivent la règle de l'app (turns du poireau, sinon du combat)", () => {
  let differs = 0;
  for (const leek of nos) {
    const rows = fightsOf(leek, null, null, null);
    const app = totalsFromFights(rows, leek);
    const old = totalsFromFights(rows, leek, { ancienneRegleSous: true });
    // Seule la part des tours sous les PT max peut changer ; le reste est identique.
    sameNumbers({ ...app, sous: null }, { ...old, sous: null }, leek);
    if (app.sous.tours !== old.sous.tours) differs++;
  }
  assert.ok(differs > 0, "la fixture porte des indicateurs de poireau sans turns");
});

test("fiche d'un poireau : combats, talent, rapports et objets", () => {
  const leek = "Pomme";
  const totals = fromDays(null, null, null).get(leek);
  const e = leekEntry(leek, leekDoc(leek), totals, catalog, {});
  const rows = fightsOf(leek, null, null, null);
  assert.strictEqual(e.combats.n, rows.length);
  assert.strictEqual(e.combats.victoires + e.combats.nuls + e.combats.defaites + e.combats.resultatInconnu, rows.length);
  assert.ok(!("echantillonTronque" in e.combats) && !("lus" in e.combats) && !("limiteDeLecture" in e.combats));
  assert.ok(e.objets.length > 0 && e.objets.every((o) => o.usage.tours > 0));
  const autres = e.autresObjetsUtilises.map((o) => o.usages);
  assert.deepStrictEqual(autres, [...autres].sort((a, b) => b - a), "les plus utilisés d'abord");
});

test("document du jour d'un autre schéma : ignoré, rien d'ajouté", () => {
  const totals = new Map([["Pomme", emptyTotals()]]);
  const [jour, d] = Object.entries(daysFx.jours)[0];
  assert.strictEqual(addDay(totals, { ...d, jour, schema: SCHEMA + 1 }, null, null), false);
  assert.strictEqual(addDay(totals, { ...d, jour }, null, null), false);
  assert.deepStrictEqual(totals.get("Pomme"), emptyTotals());
});

test("avertissements : rien si les totaux sont complets, sinon dits à Claude", () => {
  const ok = { reprise: "faite", ignores: [], plafond: null, enAttente: [], enAttenteAuMoins: false };
  assert.deepStrictEqual(dataWarnings(ok), []);
  assert.match(dataWarnings({ ...ok, reprise: "en-cours" })[0], /Reprise .* en cours.* Totaux partiels/);
  assert.match(dataWarnings({ ...ok, reprise: "jamais" })[0], /pas encore commencée.* Totaux partiels/);
  assert.match(dataWarnings({ ...ok, ignores: ["2026-12-01", "2026-12-03"] })[0], /^2 jour\(s\) ignoré\(s\).*2026-12-03, 2026-12-01/);
  assert.match(dataWarnings({ ...ok, plafond: 1080 })[0], /1080 jours/);
  const days = Array.from({ length: 12 }, (_, i) => `2026-11-${String(10 + i).padStart(2, "0")}`);
  const w = dataWarnings({ ...ok, enAttente: days, enAttenteAuMoins: true })[0];
  assert.match(w, /^Plus de 12 jour\(s\) à recalculer.*2026-11-21,.*…\. Totaux partiels\.$/);
  assert.ok(!w.includes("2026-11-11"), "10 jours cités au plus");
});

test("marqueurs à recalculer : limite atteinte sans jour listé, toujours averti (régression 31ed016)", () => {
  const ok = { reprise: "faite", ignores: [], plafond: null, enAttente: [], enAttenteAuMoins: true };
  assert.match(dataWarnings(ok)[0], /^Des jours à recalculer \(combats nouveaux ou modifiés pas encore comptés\)\. Totaux partiels\.$/);
});

test("marqueurs à recalculer : période, tri du plus récent puis limite (régression 31ed016), et leur index", () => {
  const calls = [];
  const fake = new Proxy({}, { get: (_, op) => (...args) => (calls.push([op, ...args]), fake) });
  dirtyQuery(fake, "u1", "2026-12-03", 101);
  assert.deepStrictEqual(calls, [
    ["where", "ownerUid", "==", "u1"], ["where", "jour", ">=", "2026-12-03"], ["orderBy", "jour", "desc"], ["limit", 101],
  ]);
  calls.length = 0;
  dirtyQuery(fake, "u1", null, 201);
  assert.deepStrictEqual(calls, [["where", "ownerUid", "==", "u1"], ["orderBy", "jour", "desc"], ["limit", 201]]);
  // Index composite exigé par ces requêtes (et par celles de statsJours).
  const idx = JSON.parse(fs.readFileSync(path.join(__dirname, "../../firestore.indexes.json"), "utf8")).indexes;
  for (const col of ["statsDirty", "statsJours"]) {
    assert.ok(idx.some((i) => i.collectionGroup === col && i.queryScope === "COLLECTION"
      && JSON.stringify(i.fields) === JSON.stringify([{ fieldPath: "ownerUid", order: "ASCENDING" }, { fieldPath: "jour", order: "DESCENDING" }])), col);
  }
});

test("reprise : jamais commencée, en cours, faite ; refus sans aucun total", () => {
  assert.strictEqual(repriseOf(undefined), "jamais");
  assert.strictEqual(repriseOf({ appelJusqua: 0 }), "jamais");
  assert.strictEqual(repriseOf({ reprise: { etat: "en-cours", schema: SCHEMA - 1 } }), "jamais");
  assert.strictEqual(repriseOf({ reprise: { etat: "en-cours", schema: SCHEMA } }), "en-cours");
  assert.strictEqual(repriseOf({ schema: SCHEMA - 1, reprise: { etat: "faite", schema: SCHEMA } }), "en-cours");
  assert.strictEqual(repriseOf({ schema: SCHEMA, reprise: { etat: "faite", schema: SCHEMA } }), "faite");
  assert.match(noTotalsError("jamais", 0), /pas encore calculés/);
  assert.match(noTotalsError("en-cours", 0), /en cours de calcul/);
  assert.strictEqual(noTotalsError("en-cours", 1), null);
  assert.strictEqual(noTotalsError("faite", 0), null);
});

test("document du jour mal formé : ignoré, ni NaN ni erreur", () => {
  const [jour, d] = Object.entries(daysFx.jours)[0];
  const good = { ...d, jour, schema: SCHEMA };
  const totals = new Map([["Pomme", emptyTotals()]]);
  assert.strictEqual(addDay(totals, structuredClone(good), null, null), true, "la fixture est bien formée");
  const clone = () => structuredClone(good);
  const broken = [
    (x) => { x.groupes[0].agg = { wins: 1 }; },
    (x) => { x.groupes[0].n = Number.NaN; },
    (x) => { x.groupes[0].poireaux[0].usage.items = { cle: "weapon_1" }; },
    (x) => { delete x.groupes[0].poireaux[0].rapports; },
    (x) => { x.groupes[0].poireaux[0].gaspillage.jeu = "3"; },
    (x) => { x.groupes[0].gaspillage = null; },
    (x) => { x.groupes = null; },
  ];
  for (const [i, f] of broken.entries()) {
    const t = new Map([["Pomme", emptyTotals()]]);
    const x = clone();
    f(x);
    assert.strictEqual(addDay(t, x, null, null), false, `cas ${i}`);
    assert.deepStrictEqual(t.get("Pomme"), emptyTotals(), `cas ${i} : rien d'ajouté`);
  }
});
