/*
 * Totaux de l'écran Statistiques par jour (`src/statsDays.ts`).
 *
 * Fixtures :
 * - `fixtures/stats-fights.json` = { _doc, comptes: [{ nom, poireaux }], combats } : combats rangés dans `fights/{id}`
 *   (pseudonymes), 5 jours de Paris, tous les cas décrits dans `_doc`.
 * - `fixtures/stats-days.json` = { _doc, schema, jours: { "AAAA-MM-JJ": { combats, groupes } } } : `dayAggregate` des
 *   combats de chaque jour, générée par `MAJ_FIXTURES=1 npm test` puis relue ; l'app (étape 3) la compare à son ancien
 *   calcul sur la liste des combats.
 * La référence ci-dessous refait les calculs de l'app (`lib/features/stats/stats.dart`) sur la liste des combats et les
 * compare aux sommes des groupes, pour des combinaisons de filtres : aucun combat compté deux fois. À date égale, les
 * combats sont départagés par leur id, des deux côtés.
 */
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const {
  SCHEMA, FIGHT_FIELDS, counts, dayKey, dayBounds, isDayKey, relevantView, daysToMark, dayAggregate, docSize, checkForced,
  trancheOf, retryState, encoreOf, MAX_FAILURES, RETRY_BASE_MS, FORCED_WINDOW_DAYS,
} = require("../lib/statsDays.js");
const { tally, talentsOf, expectedScore, versionKey } = require("../lib/fightSet.js");
const { leekItemUsage, reportAggregate } = require("./statsQuestionsReference.js");
const { cutCounts } = require("../lib/cuts.js");

const fightsFixture = JSON.parse(fs.readFileSync(path.join(__dirname, "fixtures/stats-fights.json"), "utf8"));
const daysPath = path.join(__dirname, "fixtures/stats-days.json");
const all = fightsFixture.combats;
const comptes = fightsFixture.comptes;
const nos = comptes.flatMap((c) => c.poireaux).sort();

/** Combats comptés, par jour de Paris. */
const byDay = {};
for (const f of all) if (counts(f)) (byDay[dayKey(f.date)] ??= []).push(f);
const computed = Object.fromEntries(Object.keys(byDay).sort().map((j) => [j, dayAggregate(byDay[j])]));

test("fixture : stats-days.json est le calcul de chaque jour", () => {
  if (process.env.MAJ_FIXTURES === "1") {
    const lines = Object.entries(computed).map(([j, d]) =>
      `    ${JSON.stringify(j)}: {\n      "combats": ${d.combats},\n      "groupes": [\n${d.groupes.map((g) => `        ${JSON.stringify(g)}`).join(",\n")}\n      ]\n    }`);
    const doc = [
      "Agrégats par jour (dayAggregate, functions/src/statsDays.ts) des combats de stats-fights.json, au schéma `schema`.",
      "Générée par `MAJ_FIXTURES=1 npm test` (functions/) : ne pas modifier à la main.",
    ];
    fs.writeFileSync(daysPath, `{\n  "_doc": ${JSON.stringify(doc)},\n  "schema": ${SCHEMA},\n  "jours": {\n${lines.join(",\n")}\n  }\n}\n`);
  }
  const fixture = JSON.parse(fs.readFileSync(daysPath, "utf8"));
  assert.strictEqual(fixture.schema, SCHEMA);
  assert.deepStrictEqual(JSON.parse(JSON.stringify(computed)), fixture.jours);
});

test("fixture : tous les cas annoncés sont présents", () => {
  const counted = all.filter(counts);
  const has = (p) => counted.some(p);
  assert.ok(counted.length >= 280, `${counted.length} combats comptés`);
  for (const t of [0, 1, 2]) assert.ok(has((f) => f.type === t), `type ${t}`);
  assert.ok(has((f) => versionKey(f.aiVersion) === "inconnue"));
  assert.ok(has((f) => f.result == null) && has((f) => f.result === "draw"));
  assert.ok(has((f) => f.type === 1 && f.usFarmerTalent === null) && has((f) => f.type === 1 && !("usFarmerTalent" in f)));
  assert.ok(has((f) => f.result === "loss" && !f.indicators) && has((f) => f.result === "loss" && f.indicators?.turnLimit));
  assert.ok(has((f) => f.fightReport?.version === 3) && has((f) => f.fightReport?.cuts) && has((f) => f.fightReport?.entities));
  assert.ok(has((f) => !f.fightReport) && has((f) => f.fightReportUnavailable != null));
  assert.ok(has((f) => (f.fightReport?.searchCuts ?? []).some((e) => /bulbe de/.test(e.who))));
  assert.ok(has((f) => f.us.some((l) => !nos.includes(l.name))), "coéquipier d'un autre fermier");
  assert.ok(counted.some((f, i) => counted.some((g, k) => k !== i && g.date === f.date)), "égalité de date");
  for (const why of [(f) => f.context === 0, (f) => f.context === 1, (f) => f.type === 3, (f) => f.status !== "done", (f) => f.date == null]) {
    assert.ok(all.some((f) => why(f) && !counts(f)));
  }
});

test("chaque combat compté est dans un seul groupe : Σ n = combats du jour", () => {
  for (const [j, d] of Object.entries(computed)) {
    assert.strictEqual(d.combats, byDay[j].length, j);
    assert.strictEqual(d.groupes.reduce((a, g) => a + g.n, 0), d.combats, j);
    const ids = d.groupes.flatMap((g) => g.combats.id);
    assert.deepStrictEqual([...ids].sort(), byDay[j].map((f) => f.id).sort(), j);
    for (const g of d.groupes) {
      assert.strictEqual(g.combats.t.length, g.n);
      assert.deepStrictEqual(g.poireaux.map((p) => p.nom), g.compo);
      assert.strictEqual(g.agg.wins + g.agg.draws + g.agg.losses + g.agg.unknown, g.n);
    }
  }
});

test("aucun champ undefined ; tableaux sans tableau imbriqué (Firestore)", () => {
  const walk = (v, where, inArray) => {
    assert.notStrictEqual(v, undefined, where);
    if (Array.isArray(v)) {
      assert.ok(!inArray, `${where} : tableau dans un tableau`);
      v.forEach((x, i) => walk(x, `${where}[${i}]`, true));
    } else if (v && typeof v === "object") for (const [k, x] of Object.entries(v)) walk(x, `${where}.${k}`, false);
    else if (typeof v === "number") assert.ok(Number.isFinite(v), where);
  };
  for (const [j, d] of Object.entries(computed)) walk(d, j, false);
});

test("vue utile : mêmes totaux sur la vue et sur les seuls champs lus (select)", () => {
  const pick = (f) => Object.fromEntries(FIGHT_FIELDS.filter((k) => k in f).map((k) => [k, f[k]]));
  for (const [j, rows] of Object.entries(byDay)) {
    assert.deepStrictEqual(dayAggregate(rows.map(relevantView)), computed[j], `${j} : vue`);
    assert.deepStrictEqual(dayAggregate(rows.map(pick)), computed[j], `${j} : select`);
  }
  for (const f of all) assert.deepStrictEqual(relevantView(pick(f)), relevantView(f), String(f.id));
});

test("taille d'un document du jour : fixture, puis 500 combats sur un jour", (t) => {
  for (const [j, d] of Object.entries(computed)) {
    const size = docSize(`statsJours/uid-eleveur_${j}`, { ownerUid: "uid-eleveur", jour: j, schema: SCHEMA, debut: 0, fin: 0, luA: 0, ...d });
    t.diagnostic(`${j} : ${d.combats} combats, ${d.groupes.length} groupes, ${size} octets`);
    assert.ok(size < 100_000);
  }
  // Jour très chargé : tous les combats de la fixture ramenés sur un seul jour (5 jours en un, ≈ 300), puis doublés.
  const start = dayBounds("2026-12-10").debut;
  const heavy = [];
  for (let k = 0; heavy.length < 500; k++) {
    for (const f of all.filter(counts)) heavy.push({ ...f, id: f.id + k * 1e6, date: start + ((f.date - start) % 86400 + 86400) % 86400 });
  }
  const d = dayAggregate(heavy.slice(0, 500));
  const size = docSize("statsJours/uid-eleveur_2026-12-10", { ownerUid: "uid-eleveur", jour: "2026-12-10", schema: SCHEMA, debut: 0, fin: 0, luA: 0, ...d });
  t.diagnostic(`500 combats sur un jour : ${d.groupes.length} groupes, ${size} octets`);
  assert.ok(size < 300_000, `${size} octets`);
});

test("jour civil de Paris : minuit, changements d'heure", () => {
  assert.strictEqual(dayKey(Date.UTC(2026, 11, 9, 22, 59, 59) / 1000), "2026-12-09");
  assert.strictEqual(dayKey(Date.UTC(2026, 11, 9, 23, 0, 0) / 1000), "2026-12-10");
  assert.strictEqual(dayKey(Date.UTC(2026, 6, 1, 21, 59, 59) / 1000), "2026-07-01");
  assert.strictEqual(dayKey(Date.UTC(2026, 6, 1, 22, 0, 0) / 1000), "2026-07-02");
  assert.deepStrictEqual(dayBounds("2026-12-10"), { debut: Date.UTC(2026, 11, 9, 23) / 1000, fin: Date.UTC(2026, 11, 10, 23) / 1000 });
  const h = (j) => (dayBounds(j).fin - dayBounds(j).debut) / 3600;
  assert.deepStrictEqual([h("2026-03-29"), h("2026-10-25"), h("2026-07-01")], [23, 25, 24]);
  assert.strictEqual(dayBounds("2026-03-29").debut, Date.UTC(2026, 2, 28, 23) / 1000);
  assert.strictEqual(dayBounds("2026-10-26").debut, Date.UTC(2026, 9, 25, 23) / 1000);
  assert.strictEqual(dayBounds("2027-01-01").debut, Date.UTC(2026, 11, 31, 23) / 1000);
});

test("jours de forcer : format, doublons, borne, fenêtre des 400 derniers jours", () => {
  const now = Date.UTC(2026, 11, 10, 12);
  assert.deepStrictEqual(checkForced(undefined, now), { ok: true, jours: [], horsFenetre: [] });
  assert.deepStrictEqual(checkForced(["2026-12-09", "2026-12-10", "2026-12-09"], now), { ok: true, jours: ["2026-12-09", "2026-12-10"], horsFenetre: [] });
  for (const bad of ["2026-12-10", ["2026-02-30"], ["10/12/2026"], [20261210], Array(41).fill("2026-12-10")]) {
    assert.strictEqual(checkForced(bad, now).ok, false, JSON.stringify(bad).slice(0, 40));
  }
  assert.ok(isDayKey("2028-02-29") && !isDayKey("2026-02-29"));
  // 400 jours avant le 10 décembre 2026 : 5 novembre 2025 ; demain (horloges décalées) accepté, après-demain non.
  assert.strictEqual(FORCED_WINDOW_DAYS, 400);
  assert.deepStrictEqual(checkForced(["2025-11-04", "2025-11-05", "2026-12-11", "2026-12-12", "2016-01-01"], now), {
    ok: true, jours: ["2025-11-05", "2026-12-11"], horsFenetre: ["2025-11-04", "2026-12-12", "2016-01-01"],
  });
});

test("jour marqué en échec : attente croissante, puis abandon", () => {
  const now = Date.UTC(2026, 11, 10, 12);
  const min = 60_000;
  assert.strictEqual(RETRY_BASE_MS, 15 * min);
  for (const e of [undefined, null, 0, NaN, "2"]) assert.strictEqual(retryState(e, now, now), "pret", String(e));
  assert.strictEqual(retryState(1, now - 14 * min, now), "differe");
  assert.strictEqual(retryState(1, now - 15 * min, now), "pret");
  assert.strictEqual(retryState(2, now - 29 * min, now), "differe");
  assert.strictEqual(retryState(3, now - 59 * min, now), "differe");
  assert.strictEqual(retryState(3, now - 60 * min, now), "pret");
  assert.strictEqual(retryState(MAX_FAILURES, now - 1e9, now), "abandon");
  assert.strictEqual(retryState(1, undefined, now), "pret");
});

test("encore : ni jour différé ou en échec, ni reprise arrêtée par une erreur ne font rappeler", () => {
  assert.strictEqual(encoreOf(0, 0, "faite", false), false);
  assert.strictEqual(encoreOf(1, 0, "faite", false), true);
  // Jour en échec pendant l'appel (marqueur remis) ou en attente : seul marqueur restant, pas de rappel.
  assert.strictEqual(encoreOf(1, 1, "faite", false), false);
  assert.strictEqual(encoreOf(3, 1, "faite", false), true);
  assert.strictEqual(encoreOf(0, 0, "en-cours", false), true);
  assert.strictEqual(encoreOf(0, 0, "en-cours", true), false);
  assert.strictEqual(encoreOf(0, 0, "occupee", false), true);
});

test("valeurs non finies (NaN, ±Infinity) : hors de tout total et de toute dernière valeur", () => {
  const f = all.find((x) => counts(x) && x.type === 0 && x.result === "loss" && x.indicators?.leeks?.length);
  const leek = f.indicators.leeks[0].name;
  for (const bad of [NaN, Infinity, -Infinity]) {
    const g = {
      ...f,
      us: f.us.map((l) => ({ ...l, talent: bad, level: bad })),
      them: (f.them ?? []).map((l) => ({ ...l, talent: bad })),
      indicators: {
        ...f.indicators, turns: bad, enemyLifePct: bad, turnLimit: false,
        leeks: f.indicators.leeks.map((l) => ({ ...l, turns: bad, tpUnder: bad, deathTurn: bad, uses: { chip_1: bad } })),
      },
    };
    const d = dayAggregate([g]);
    const walk = (v, where) => {
      if (typeof v === "number") assert.ok(Number.isFinite(v), `${where} = ${v}`);
      else if (Array.isArray(v)) v.forEach((x, i) => walk(x, `${where}[${i}]`));
      else if (v && typeof v === "object") for (const [k, x] of Object.entries(v)) walk(x, `${where}.${k}`);
    };
    walk(d, String(bad));
    const p = d.groupes[0].poireaux.find((x) => x.nom === leek);
    assert.strictEqual(p.talent, null);
    assert.strictEqual(p.niveau, null);
    assert.strictEqual(p.usage.combats, 0);
    assert.strictEqual(d.groupes[0].defaites.sansIndicateurs, 1);
  }
});

test("combat compté : terminé, hors test et défi, solo, fermier ou équipe, daté", () => {
  const f = { status: "done", context: 2, type: 0, date: 1796857200 };
  assert.ok(counts(f) && counts({ ...f, context: 3 }) && counts({ ...f, context: undefined }) && counts({ ...f, type: 2 }));
  for (const x of [{ status: "pending" }, { context: 0 }, { context: 1 }, { type: 3 }, { type: undefined }, { date: null }, { date: "1796857200" }]) {
    assert.ok(!counts({ ...f, ...x }), JSON.stringify(x));
  }
});

test("jours à marquer : seulement si la vue utile change", () => {
  const f = all.find((x) => counts(x) && x.type === 0 && x.fightReport?.version === 3);
  const j = dayKey(f.date);
  const mark = (a, b) => daysToMark(a, b).map((d) => `${d.uid}_${d.jour}`);
  assert.deepStrictEqual(mark(f, { ...f, seed: 1, winner: 2, archived: false, usNames: [], fightReportError: "x" }), []);
  assert.deepStrictEqual(mark(f, { ...f, indicatorsFailedAt: "2026-12-10", us: f.us.map((l) => ({ ...l, stats: { tp: 99 } })) }), []);
  assert.deepStrictEqual(mark(f, { ...f, result: f.result === "win" ? "loss" : "win" }), [`uid-eleveur_${j}`]);
  assert.deepStrictEqual(mark(f, { ...f, fightReportUnavailable: "2026-12-10" }), [`uid-eleveur_${j}`]);
  assert.deepStrictEqual(mark(f, { ...f, aiVersion: { ...f.aiVersion, number: 99 } }), [`uid-eleveur_${j}`]);
  assert.deepStrictEqual(mark(f, { ...f, fightReport: { ...f.fightReport, tp: [] } }), [`uid-eleveur_${j}`]);
  // Rapport complet rangé à part, résumé gardé : même vue.
  assert.deepStrictEqual(mark(f, { ...f, fightReport: { ...f.fightReport, entities: [] } }), []);
  assert.deepStrictEqual(mark({ ...f, status: "pending" }, f), [`uid-eleveur_${j}`]);
  assert.deepStrictEqual(mark(null, f), [`uid-eleveur_${j}`]);
  assert.deepStrictEqual(mark(f, null), [`uid-eleveur_${j}`]);
  assert.deepStrictEqual(mark({ ...f, context: 0 }, { ...f, context: 0, result: "loss" }), []);
  assert.deepStrictEqual(mark(f, { ...f, date: f.date + 86400 }), [`uid-eleveur_${j}`, `uid-eleveur_${dayKey(f.date + 86400)}`]);
  assert.deepStrictEqual(mark(f, { ...f, ownerUid: "autre" }), [`uid-eleveur_${j}`, `autre_${j}`]);
  assert.deepStrictEqual(mark({ ...f, ownerUid: undefined }, { ...f, ownerUid: undefined, result: "draw" }), []);
});

test("tranches d'écart de talent : bornes de l'app", () => {
  assert.deepStrictEqual([-200, -199, -100, -99, -51, -50, 50, 51, 99, 100, 199, 200].map(trancheOf), [0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6]);
});

// ---------------------------------------------------------------------------------------------------------------------
// Référence : calculs de l'app (stats.dart) sur la liste des combats, et les mêmes à partir des groupes.

const scoreOf = (r) => (r === "win" ? 1 : r === "draw" ? 0.5 : r === "loss" ? 0 : null);
const namesOf = (f) => (f.us ?? []).filter((x) => typeof x?.name === "string").map((x) => x.name);
const byDateId = (a, b) => a.date - b.date || (a.id ?? 0) - (b.id ?? 0);
const newAgg = () => ({ wins: 0, draws: 0, losses: 0, unknown: 0, rated: 0, score: 0, expected: 0, variance: 0 });
function aggAdd(a, result, e) {
  const s = scoreOf(result);
  if (s == null) return void a.unknown++;
  if (s === 1) a.wins++;
  else if (s === 0) a.losses++;
  else a.draws++;
  if (e == null) return;
  a.rated++;
  a.score += s;
  a.expected += e;
  a.variance += e * (1 - e);
}
const expectedOf = (f) => {
  const t = talentsOf(f);
  return t ? expectedScore(t.us, t.them) : null;
};

/** `filtrer` de l'app (période : jours civils de `jours`, null : tout), trié par date puis id. */
function filterFights({ type, jours, leek, parmi, version }) {
  return all.filter((f) => {
    if (!counts(f)) return false;
    if (type != null && f.type !== type) return false;
    if (jours && !jours.includes(dayKey(f.date))) return false;
    if (version != null && versionKey(f.aiVersion) !== version) return false;
    if (leek != null) return namesOf(f).includes(leek);
    return namesOf(f).some((n) => parmi.includes(n));
  }).sort(byDateId);
}

/** Groupes retenus par les mêmes filtres (ce que fera l'app à l'étape 3). */
function filterGroups({ type, jours, leek, parmi, version }) {
  return Object.entries(computed).filter(([j]) => !jours || jours.includes(j)).flatMap(([, d]) => d.groupes).filter((g) =>
    (type == null || g.type === type) && (version == null || g.version === version)
    && (leek != null ? g.compo.includes(leek) : g.compo.some((n) => parmi.includes(n))));
}

const close = (a, b, where) => assert.ok(Math.abs(a - b) <= 1e-9 * Math.max(1, Math.abs(a)), `${where} : ${a} ≠ ${b}`);
function sameNumbers(a, b, where) {
  if (typeof a === "number") return close(a, b, where);
  if (Array.isArray(a)) {
    assert.strictEqual(a.length, b.length, `${where} : longueur`);
    return a.forEach((x, i) => sameNumbers(x, b[i], `${where}[${i}]`));
  }
  if (a && typeof a === "object") {
    assert.deepStrictEqual(Object.keys(a).sort(), Object.keys(b).sort(), where);
    return Object.keys(a).forEach((k) => sameNumbers(a[k], b[k], `${where}.${k}`));
  }
  assert.deepStrictEqual(a, b, where);
}

/** Premier combat d'une version dans les groupes : (date, id) le plus petit. */
const firstOf = (gs) => gs.reduce((m, g) => (!m || g.premier < m.premier || (g.premier === m.premier && (g.premierId ?? 0) < (m.premierId ?? 0)) ? g : m), null);

function reference(fights, leek, parmi) {
  const versions = new Map();
  const waste = new Map();
  const tranches = Array.from({ length: 7 }, newAgg);
  const def = { total: 0, mortTot: 0, mortTard: 0, limiteLoin: 0, limitePresque: 0, sansIndicateurs: 0 };
  const perLeek = {};
  const debuts = [];
  for (const f of fights) {
    for (const n of new Set(namesOf(f))) if (parmi.includes(n)) perLeek[n] = (perLeek[n] ?? 0) + 1;
    const e = expectedOf(f);
    const v = versionKey(f.aiVersion);
    if (v !== "inconnue") {
      if (!versions.has(v)) {
        versions.set(v, { aiVersion: { commit: f.aiVersion.commit, number: f.aiVersion.number }, debut: f.date, n: 0, agg: newAgg() });
        debuts.push([v, f.aiVersion.number ?? null, f.date]);
        waste.set(v, { combats: 0, tours: 0, toursSous: 0, analyses: 0, ecourtees: 0, jeu: 0, nonDistinguees: 0 });
      }
      const b = versions.get(v);
      b.n++;
      aggAdd(b.agg, f.result, e);
      const w = waste.get(v);
      w.combats++;
      for (const l of f.indicators?.leeks ?? []) {
        if (leek != null && l.name !== leek) continue;
        const turns = l.turns ?? f.indicators?.turns;
        if (typeof l.tpUnder !== "number" || typeof turns !== "number" || turns <= 0) continue;
        w.tours += Math.trunc(turns);
        w.toursSous += Math.trunc(l.tpUnder);
      }
      const c = f.fightReport ? cutCounts(f.fightReport, leek) : null;
      if (c) {
        w.analyses++;
        w.ecourtees += c.ecourtees;
        w.jeu += c.jeu;
        w.nonDistinguees += c.nonDistinguees;
      }
    }
    const t = talentsOf(f);
    if (t) aggAdd(tranches[trancheOf(t.us - t.them)], f.result, e);
    if (f.result === "loss") {
      def.total++;
      const ind = f.indicators;
      const deaths = (ind?.leeks ?? []).map((l) => l.deathTurn).filter((x) => typeof x === "number");
      const death = deaths.length ? Math.min(...deaths) : null;
      if (ind?.turnLimit === true && typeof ind?.enemyLifePct === "number") ind.enemyLifePct >= 50 ? def.limiteLoin++ : def.limitePresque++;
      else if (ind?.turnLimit !== true && death != null) death <= 5 ? def.mortTot++ : def.mortTard++;
      else def.sansIndicateurs++;
    }
  }
  const todo = fights.filter((f) => Number.isInteger(f.id) && f.fightReportUnavailable == null && f.fightReport?.version !== 3)
    .sort((a, b) => b.date - a.date || b.id - a.id).map((f) => f.id);
  return {
    n: fights.length, versions: Object.fromEntries(versions), waste: Object.fromEntries(waste), debuts,
    tranches: tranches.map((a) => ({ n: a.rated, score: a.score, attendu: a.expected })), def, perLeek, todo,
  };
}

function fromGroups(gs, leek, parmi) {
  const versions = {};
  const waste = {};
  const tranches = Array.from({ length: 7 }, () => ({ n: 0, score: 0, attendu: 0 }));
  const def = { total: 0, mortTot: 0, mortTard: 0, limiteLoin: 0, limitePresque: 0, sansIndicateurs: 0 };
  const perLeek = {};
  const keys = [...new Set(gs.map((g) => g.version))].filter((v) => v !== "inconnue");
  for (const v of keys) {
    const of = gs.filter((g) => g.version === v);
    const first = firstOf(of);
    const agg = newAgg();
    const w = { combats: 0, tours: 0, toursSous: 0, analyses: 0, ecourtees: 0, jeu: 0, nonDistinguees: 0 };
    for (const g of of) {
      for (const k of Object.keys(agg)) agg[k] += g.agg[k];
      const p = leek == null ? null : g.poireaux.find((x) => x.nom === leek);
      w.combats += g.n;
      w.analyses += g.gaspillage.analyses;
      for (const k of ["tours", "toursSous", "ecourtees", "jeu", "nonDistinguees"]) w[k] += (p ?? g).gaspillage[k];
    }
    versions[v] = { aiVersion: first.aiVersion, debut: first.premier, n: of.reduce((a, g) => a + g.n, 0), agg };
    waste[v] = w;
  }
  for (const g of gs) {
    for (let i = 0; i < 7; i++) for (const k of ["n", "score", "attendu"]) tranches[i][k] += g.tranches[k][i];
    for (const k of Object.keys(def)) def[k] += g.defaites[k];
    for (const n of g.compo) if (parmi.includes(n)) perLeek[n] = (perLeek[n] ?? 0) + g.n;
  }
  const debuts = keys.map((v) => firstOf(gs.filter((g) => g.version === v)))
    .sort((a, b) => a.premier - b.premier || (a.premierId ?? 0) - (b.premierId ?? 0))
    .map((g) => [g.version, g.aiVersion.number ?? null, g.premier]);
  const todo = gs.flatMap((g) => g.combats.id.map((id, i) => ({ id, t: g.combats.t[i], r: g.combats.rapport[i] })))
    .filter((x) => x.id != null && x.r >= 0 && x.r !== 3).sort((a, b) => b.t - a.t || b.id - a.id).map((x) => x.id);
  return { n: gs.reduce((a, g) => a + g.n, 0), versions, waste, debuts, tranches, def, perLeek, todo };
}

/** Carte 1 : points (date, id, écart) d'un poireau, par date puis id. */
const ecartsRef = (fights, leek) => fights.filter((f) => namesOf(f).includes(leek)).flatMap((f) => {
  const e = expectedOf(f), s = scoreOf(f.result);
  return e == null || s == null ? [] : [[f.date, f.id, (s - e) * 100]];
});
const ecartsGroups = (gs, leek) => gs.filter((g) => g.compo.includes(leek))
  .flatMap((g) => g.combats.t.map((t, i) => [t, g.combats.id[i], g.combats.ecart[i]])).filter((x) => x[2] != null)
  .sort((a, b) => a[0] - b[0] || a[1] - b[1]);

/** Carte 2 : dernier point de chaque jour de Paris (téléphone à l'heure de Paris) et nombre de combats où la valeur est connue. */
function evolutionRef(fights, leek, champ) {
  const days = {};
  let n = 0;
  for (const f of fights) {
    const v = f.us.find((x) => x.name === leek)?.[champ];
    if (typeof v !== "number") continue;
    n++;
    days[dayKey(f.date)] = [f.date, v];
  }
  return { n, points: Object.values(days).sort((a, b) => a[0] - b[0]) };
}
function evolutionGroups(gs, leek, champ) {
  const days = {};
  let n = 0;
  for (const g of gs) {
    const p = g.poireaux.find((x) => x.nom === leek);
    const last = p?.[champ === "level" ? "niveau" : "talent"];
    if (!last) continue;
    n += last.n;
    const j = dayKey(last.t);
    const cur = days[j];
    if (!cur || last.t > cur.t || (last.t === cur.t && (last.id ?? 0) > (cur.id ?? 0))) days[j] = last;
  }
  return { n, points: Object.values(days).sort((a, b) => a.t - b.t).map((x) => [x.t, x.v]) };
}

/** Carte 7, comme `usageEquipement` : items (usages, tours, équipé au dernier combat), filtrés comme l'écran. */
function usageRef(fights, leek) {
  const out = { combats: 0, tours: 0, items: {} };
  let last = new Set();
  for (const f of fights) {
    const l = (f.indicators?.leeks ?? []).find((x) => x.name === leek);
    const turns = l?.turns ?? f.indicators?.turns;
    if (!l || typeof turns !== "number") continue;
    out.combats++;
    out.tours += Math.trunc(turns);
    const eq = f.us.find((x) => x.name === leek)?.equipment;
    const worn = new Set(eq ? [...(eq.weapons ?? []).map((w) => `weapon_${w}`), ...(eq.chips ?? []).map((c) => `chip_${c}`)] : []);
    if (worn.size) last = worn;
    const uses = l.uses ?? {};
    for (const k of new Set([...worn, ...Object.keys(uses)])) {
      const it = (out.items[k] ??= { uses: 0, tours: 0 });
      it.tours += Math.trunc(turns);
      it.uses += typeof uses[k] === "number" ? Math.trunc(uses[k]) : 0;
    }
  }
  for (const [k, it] of Object.entries(out.items)) {
    it.equipe = last.has(k);
    if (last.size && !it.equipe) delete out.items[k];
  }
  return out;
}
function usageGroups(gs, leek) {
  const out = { combats: 0, tours: 0, items: {} };
  let last = null;
  for (const g of gs) {
    const p = g.poireaux.find((x) => x.nom === leek);
    if (!p) continue;
    out.combats += p.usage.combats;
    out.tours += p.usage.tours;
    for (const it of p.usage.items) {
      const o = (out.items[it.cle] ??= { uses: 0, tours: 0 });
      o.uses += it.u;
      o.tours += it.t;
    }
    const d = p.usage.dernier;
    if (d && (!last || d.t > last.t || (d.t === last.t && (d.id ?? 0) > (last.id ?? 0)))) last = d;
  }
  const worn = new Set(last?.cles ?? []);
  for (const [k, it] of Object.entries(out.items)) {
    it.equipe = worn.has(k);
    if (worn.size && !it.equipe) delete out.items[k];
  }
  return out;
}

const scopes = [
  { nom: "tous", parmi: nos },
  ...comptes.map((c) => ({ nom: `compte ${c.nom}`, parmi: c.poireaux })),
  ...["Pomme", "Navet", "Radis", "Fenouil"].map((l) => ({ nom: l, leek: l, parmi: nos })),
];
const periods = [{ nom: "tout", jours: null }, { nom: "2 jours", jours: ["2026-12-07", "2026-12-08"] }];

test("référence : cartes recalculées sur la liste des combats = sommes des groupes", () => {
  let checked = 0;
  for (const type of [null, 0, 1, 2]) {
    for (const version of [null, "a1b2c3d", "e4f5a6b", "inconnue"]) {
      for (const s of scopes) {
        for (const p of periods) {
          const filters = { type, version, leek: s.leek ?? null, parmi: s.parmi, jours: p.jours };
          const where = `type ${type} · version ${version} · ${s.nom} · ${p.nom}`;
          const fights = filterFights(filters);
          const gs = filterGroups(filters);
          sameNumbers(fromGroups(gs, s.leek ?? null, s.parmi), reference(fights, s.leek ?? null, s.parmi), where);
          const leeks = s.leek ? [s.leek] : Object.keys(reference(fights, null, s.parmi).perLeek);
          for (const l of leeks) {
            sameNumbers(ecartsGroups(gs, l), ecartsRef(fights, l), `${where} · écarts ${l}`);
            for (const champ of ["talent", "level"]) sameNumbers(evolutionGroups(gs, l, champ), evolutionRef(fights, l, champ), `${where} · ${champ} ${l}`);
            sameNumbers(usageGroups(gs, l), usageRef(fights, l), `${where} · équipement ${l}`);
          }
          checked += fights.length;
        }
      }
    }
  }
  assert.ok(checked > 3000, `${checked} combats vérifiés`);
});

test("référence serveur (questions sur les statistiques) : tally, usage et rapports d'un poireau = sommes des groupes", () => {
  for (const type of [null, 0, 1, 2]) {
    for (const leek of nos) {
      const fights = filterFights({ type, leek, parmi: nos, jours: null });
      const gs = filterGroups({ type, leek, parmi: nos, jours: null });
      const where = `type ${type} · ${leek}`;
      const t = tally(fights);
      const agg = newAgg();
      for (const g of gs) for (const k of Object.keys(agg)) agg[k] += g.agg[k];
      sameNumbers(agg, { wins: t.wins, draws: t.draws, losses: t.losses, unknown: t.unknown, rated: t.rated, score: t.score, expected: t.expected, variance: t.variance }, where);
      const u = leekItemUsage(fights, leek);
      const ug = usageGroups(gs, leek);
      assert.strictEqual(ug.combats, u.combats, where);
      assert.strictEqual(ug.tours, u.tours, where);
      const items = {};
      for (const g of gs) for (const it of g.poireaux.find((p) => p.nom === leek).usage.items) {
        items[it.cle] = { uses: (items[it.cle]?.uses ?? 0) + it.u, tours: (items[it.cle]?.tours ?? 0) + it.t };
      }
      sameNumbers(items, Object.fromEntries(Object.entries(u.items).map(([k, it]) => [k, { uses: it.uses, tours: it.tours }])), `${where} · items`);
      const r = reportAggregate(fights, leek);
      const sum = (f) => gs.reduce((a, g) => a + f(g, g.poireaux.find((p) => p.nom === leek)), 0);
      assert.strictEqual(sum((g) => g.gaspillage.analyses), r.combatsRapportes, where);
      assert.strictEqual(sum((g, p) => p.gaspillage.ecourtees), r.recherchesEcourtees, where);
      assert.strictEqual(sum((g, p) => p.gaspillage.jeu), r.coupuresDuJeu, where);
      assert.strictEqual(sum((g, p) => p.gaspillage.nonDistinguees), r.coupuresNonDistinguees, where);
      assert.strictEqual(sum((g, p) => p.rapports.tpTours), r.toursAvecPT, where);
      const lost = sum((g, p) => p.rapports.tpPerdus);
      assert.strictEqual(r.toursAvecPT ? Math.round((lost / r.toursAvecPT) * 10) / 10 : null, r.ptPerdusParTour, where);
    }
  }
});
