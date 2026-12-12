const test = require("node:test");
const assert = require("node:assert");
const {
  applyControl, eloVerdict, focusOf, openSheets, ranges, reduceLogs, sheetOf, SHEET_MAX_CHARS, ticketAllowed, uncontrolled, verdictEntry,
} = require("../lib/reviewData.js");

test("verdict Elo : talents égaux, 3 victoires sur 4", () => {
  const f = (result) => ({ result, us: [{ talent: 1000 }], them: [{ talent: 1000 }] });
  const v = eloVerdict([f("win"), f("win"), f("win"), f("loss"), { result: "win", us: [], them: [] }]);
  assert.deepStrictEqual({ n: v.n, observed: v.observed, expected: v.expected, gap: v.gap }, { n: 4, observed: 3, expected: 2, gap: 1 });
  assert.strictEqual(v.chance, 0.32); // variance 4 × 0,25 = 1, écart 1 : z = 1, p bilatéral ≈ 0,32
});

test("verdict Elo d'un combat fermier : talent des fermiers, pas la moyenne des poireaux", () => {
  const v = eloVerdict([{ type: 1, result: "win", usFarmerTalent: 1000, themFarmerTalent: 1000, us: [{ talent: 100 }], them: [{ talent: 2000 }] }]);
  assert.deepStrictEqual({ n: v.n, observed: v.observed, expected: v.expected }, { n: 1, observed: 1, expected: 0.5 });
  assert.strictEqual(eloVerdict([{ type: 1, result: "win", us: [{ talent: 1000 }], them: [{ talent: 1000 }] }]).n, 0);
});

test("journal réduit : lignes de décision par tour, recherches écourtées et coupures du jeu, version, budget", () => {
  const raw = { 98: {
    10: [[1, 1, "Version : 3 (1a77a01) — x"], [1, 1, "[Book] beam 8.3: [81>81 - dmg 0.0 heal 0.0 danger 12.30000001 s 7.5]"], [1, 1, "COUPURE [livre] : …"], [1, 1, "[Book] chosen: [81>81 s 7.5]"]],
    12: [[1, 4, "COUPURE [jeu] : … module rechargé au tour 2. …"], [1, 1, "[Guard] context reloaded at turn 2: …"]],
    14: [[1, 1, "[History] T1 TP 4/10 MP 6/6 dealt 0 taken 0"], [1, 1, "[Speech] Greeting"]],
  } };
  const r = reduceLogs(raw);
  assert.strictEqual(r.version, "Version : 3 (1a77a01) — x");
  assert.strictEqual(r.searchCuts, 1);
  assert.strictEqual(r.gameCuts, 1);
  // Ligne `beam` gardée (tour détaillé), nombres bruts écrits à une décimale, chaque ligne préfixée par son tour.
  assert.deepStrictEqual(r.lines, [
    "T1 [Book] beam 8.3: [81>81 - dmg 0.0 heal 0.0 danger 12.3 s 7.5]", "T1 [Book] chosen: [81>81 s 7.5]", "T1 [History] T1 TP 4/10 MP 6/6 dealt 0 taken 0",
  ]);
  assert.strictEqual(r.truncated, false);
  assert.strictEqual(r.troncature, null);
  // Lignes de base au-delà de la moitié du budget : le tour est omis, et la coupure annoncée.
  const small = reduceLogs(raw, 120);
  assert.deepStrictEqual(small.lines, []);
  assert.strictEqual(small.truncated, true);
  assert.match(small.troncature, /tours omis 1$/);
});

test("plages de tours", () => {
  assert.strictEqual(ranges([5, 1, 2, 3, 9, 10]), "1-3, 5, 9-10");
  assert.strictEqual(ranges([]), "");
});

test("passe contradictoire : seul un « confirmée » explicite ouvre un ticket", () => {
  const failles = [{ titre: "a" }, { titre: "b" }, { titre: "c" }];
  const out = applyControl(failles, { avis: [
    { faille: 1, verdict: "infirmée", motif: "le total beam du plan écarté est plus bas", ligneDecisive: "55699325 T12 beam -1292.2" },
    { faille: 2, verdict: "confirmée", motif: "ok", ligneDecisive: "x" },
    { faille: 9, verdict: "confirmée", motif: "hors des failles", ligneDecisive: "" },
    { faille: 3, verdict: "peut-être", motif: "verdict inconnu", ligneDecisive: "" },
  ] });
  assert.deepStrictEqual(out.map((f) => f.controle.verdict), ["infirmée", "confirmée", "non tranchée"]);
  assert.deepStrictEqual(out.map(ticketAllowed), [false, true, false]);
  // Deux avis pour la même faille : aucun n'est retenu.
  const twice = applyControl([{}], { avis: [{ faille: 1, verdict: "confirmée", motif: "", ligneDecisive: "" }, { faille: 1, verdict: "infirmée", motif: "", ligneDecisive: "" }] });
  assert.strictEqual(twice[0].controle.verdict, "non tranchée");
  assert.strictEqual(applyControl([{}], null)[0].controle.verdict, "non tranchée");
  assert.strictEqual(uncontrolled([{}], "API indisponible")[0].controle.verdict, "non tranchée");
  assert.strictEqual(ticketAllowed({ titre: "revue d'avant la passe" }), false);
});

test("tours cités par les failles, par combat lu", () => {
  const failles = [{ faits: [
    { texte: "Les tours 35, 38 et 39 se jouent à 0 PT.", source: "combat 55699323, lignes [History] T35 à T44" },
    { texte: "Attaque écartée au tour 12.", source: "combat 55699325, T12, ligne [Book] unchosen" },
    { texte: "Plan vide.", source: "lignes [Book] chosen, T7" },
  ] }];
  const f = focusOf(failles, [55699323, 55699325]);
  assert.deepStrictEqual(f.get(55699323), [7, 35, 44]);
  assert.deepStrictEqual(f.get(55699325), [7, 12]);
});

test("fiche et mémoire des verdicts : taille bornée, dernier commentaire, fiches ouvertes", () => {
  const sheet = sheetOf(Buffer.from("é".repeat(SHEET_MAX_CHARS + 5)).toString("base64"), "docs/avant-de-juger.md");
  assert.strictEqual(sheet.tronquee, true);
  assert.strictEqual(sheet.texte.length, SHEET_MAX_CHARS);
  const e = verdictEntry({ number: 102, title: "Kassbi — se cache trop", state: "closed", labels: [{ name: "wontfix" }] },
    [{ body: "Vérification…" }, { body: "x".repeat(30) }], 10);
  assert.deepStrictEqual(e, { numero: 102, titre: "Kassbi — se cache trop", etat: "fermé", etiquettes: ["wontfix"], dernierCommentaire: "xxxxxxxxxx… (coupé)" });
  assert.deepStrictEqual(openSheets([{ name: "README.md" }, { name: "327-l-ordre-d-un-bulbe.md" }, { name: "401-repli-gele.md" }]),
    ["401 repli gele", "327 l ordre d un bulbe"]);
});
