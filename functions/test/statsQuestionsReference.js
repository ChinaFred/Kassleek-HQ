/*
 * Ancien calcul des questions sur les statistiques (`src/statsQuestions.ts` avant les totaux par jour), gardé comme
 * référence des tests : il recalcule les totaux d'un poireau sur la liste de ses combats (triés par date croissante),
 * comme le faisait `buildContext` à partir de `selectFights`. `test/statsQuestions.test.js` le compare à la somme des
 * groupes des documents du jour (`addDay`). Pas un fichier de test (`*.test.js`) : il n'est lancé que par eux.
 */
const { cutCounts } = require("../lib/cuts.js");
const { reportSummary } = require("../lib/fightReport.js");
const { tally } = require("../lib/fightSet.js");

const num = (v) => (typeof v === "number" && Number.isFinite(v) ? v : null);
const round1 = (v) => Math.round(v * 10) / 10;

/** Usages par objet d'un poireau (carte « Mon équipement sert-il ? »), `equipe` : porté au dernier combat équipé. */
function leekItemUsage(fights, name) {
  let combats = 0;
  let tours = 0;
  const items = {};
  let last = new Set();
  for (const f of fights) {
    const l = (f.indicators?.leeks ?? []).find((x) => x?.name === name);
    const turns = num(l?.turns ?? f.indicators?.turns);
    if (!l || turns == null) continue;
    combats++;
    tours += turns;
    const eq = (f.us ?? []).find((x) => x?.name === name)?.equipment;
    const worn = new Set([...(eq?.weapons ?? []).map((w) => `weapon_${w}`), ...(eq?.chips ?? []).map((c) => `chip_${c}`)]);
    if (worn.size) last = worn;
    const uses = l.uses ?? {};
    for (const k of new Set([...worn, ...Object.keys(uses)])) {
      const it = (items[k] ??= { uses: 0, tours: 0, equipe: false });
      it.tours += turns;
      it.uses += num(uses[k]) ?? 0;
    }
  }
  for (const [k, it] of Object.entries(items)) it.equipe = last.has(k);
  return { combats, tours, items };
}

/** Agrégats des rapports de combat d'un poireau ; `ptPerdus` : PT non dépensés sommés (brut de `ptPerdusParTour`). */
function reportAggregate(fights, name) {
  let n = 0, recherchesEcourtees = 0, coupuresDuJeu = 0, coupuresNonDistinguees = 0, turns = 0, lost = 0;
  for (const f of fights) {
    const r = f.fightReport;
    if (!r || typeof r !== "object") continue;
    n++;
    const c = cutCounts(r, name);
    recherchesEcourtees += c.ecourtees;
    coupuresDuJeu += c.jeu;
    coupuresNonDistinguees += c.nonDistinguees;
    const tp = reportSummary(r).tp.find((e) => e.who === name);
    turns += tp?.turns ?? 0;
    lost += tp?.tpLost ?? 0;
  }
  return {
    combatsRapportes: n, recherchesEcourtees, coupuresDuJeu, coupuresNonDistinguees, toursAvecPT: turns,
    ptPerdusParTour: turns ? round1(lost / turns) : null, toursHorsDePortee: "non fourni : le rapport ne relève pas la portée",
    ptPerdus: lost,
  };
}

/**
 * Tours sous les PT max d'un poireau. `ancienne` : règle de l'ancien `buildContext` (`turns` du poireau seul, non nul) ;
 * sinon règle de l'app et des documents du jour (`turns` du poireau, sinon du combat, strictement positif, tronqué).
 */
function underTurns(fights, name, ancienne) {
  let tours = 0, toursSous = 0;
  for (const f of fights) {
    if (ancienne) {
      const l = (f.indicators?.leeks ?? []).find((x) => x?.name === name);
      if (num(l?.tpUnder) != null && num(l?.turns)) {
        toursSous += l.tpUnder;
        tours += l.turns;
      }
      continue;
    }
    for (const l of f.indicators?.leeks ?? []) {
      if (l?.name !== name) continue;
      const turns = l.turns ?? f.indicators?.turns;
      if (num(l.tpUnder) == null || num(turns) == null || !(turns > 0)) continue;
      tours += Math.trunc(turns);
      toursSous += Math.trunc(l.tpUnder);
    }
  }
  return { tours, toursSous };
}

/** Totaux d'un poireau (forme `LeekTotals`) calculés sur la liste de ses combats, triés par date croissante. */
function totalsFromFights(fights, name, { ancienneRegleSous = false } = {}) {
  const t = tally(fights);
  const u = leekItemUsage(fights, name);
  const r = reportAggregate(fights, name);
  return {
    n: fights.length,
    agg: { wins: t.wins, draws: t.draws, losses: t.losses, unknown: t.unknown, rated: t.rated, score: t.score, expected: t.expected, variance: t.variance },
    usage: { combats: u.combats, tours: u.tours, items: Object.fromEntries(Object.entries(u.items).map(([k, it]) => [k, { uses: it.uses, tours: it.tours }])) },
    sous: underTurns(fights, name, ancienneRegleSous),
    rapports: {
      combats: r.combatsRapportes, ecourtees: r.recherchesEcourtees, jeu: r.coupuresDuJeu, nonDistinguees: r.coupuresNonDistinguees,
      tpTours: r.toursAvecPT, tpPerdus: r.ptPerdus,
    },
  };
}

module.exports = { leekItemUsage, reportAggregate, underTurns, totalsFromFights };
