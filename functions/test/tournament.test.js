/*
 * Tournoi d'archétypes (`src/tournament.ts`, branché dans `src/engineProbe.ts`) : validation de la configuration venue de
 * l'écran, plan apparié par graine, mesures par axe. Les profils par défaut sont essayés sur le vrai gabarit du dépôt d'IA
 * quand il est présent à côté (`../Leekwars-AIs`), sinon sur un gabarit écrit ici.
 */
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const { HttpsError } = require("firebase-functions/v2/https");
const {
  tournamentConfig, tournamentFights, tournamentPlan, tournamentMeasures, tournamentProgress, tournamentDeadlineMs, defaultConfig, readyConfigs,
  buildCapital, DEFAULT_BUILDS, WEIGHTS, T_MAX_FIGHTS, T_FIGHTS_PER_TASK, T_MAX_DEADLINE_MS,
} = require("../lib/tournament.js");
const { probeParams, variantSource, weightLevels, profileOf, tournamentRow, runBody } = require("../lib/engineProbe.js");

const poids = (level = "normal") => Object.fromEntries(WEIGHTS.map((k) => [k, level]));
const presets = ["Equilibre", "Fonceur", "Offensif", "Prudent", "Soigneur", "Tank"].map((nom) => ({ nom, poids: poids() }));
const refused = (f) => assert.throws(f, (e) => e instanceof HttpsError && e.code === "invalid-argument");

test("configuration par défaut : valide, 4 builds × 5 profils × 4 adversaires × 6 graines, builds au même capital", () => {
  const c = tournamentConfig(defaultConfig(presets));
  assert.strictEqual(tournamentFights(c), 4 * 5 * 4 * 6);
  assert.deepStrictEqual(c.profils.map((p) => p.nom), ["Equilibre", "Fonceur", "Offensif", "Prudent", "Soigneur"]);
  assert.strictEqual(new Set(DEFAULT_BUILDS.map(buildCapital)).size, 1);
  assert.deepStrictEqual(probeParams({ mode: "tournoi", config: c, leekId: 5 }), { leekId: null, mode: "tournoi", config: c });
});

test("configuration : bornes, noms uniques, niveaux en identifiants, adversaires connus, plafond de combats", () => {
  const ok = defaultConfig(presets);
  refused(() => tournamentConfig(null));
  refused(() => tournamentConfig({ ...ok, graines: 0 }));
  refused(() => tournamentConfig({ ...ok, graines: 41 }));
  refused(() => tournamentConfig({ ...ok, graines: 40 })); // 3 200 combats
  assert.ok(4 * 5 * 4 * 40 > T_MAX_FIGHTS);
  refused(() => tournamentConfig({ ...ok, builds: [] }));
  refused(() => tournamentConfig({ ...ok, builds: [ok.builds[0], ok.builds[0]] }));
  refused(() => tournamentConfig({ ...ok, builds: [{ ...ok.builds[0], strength: 1e9 }, ...ok.builds.slice(1)] }));
  refused(() => tournamentConfig({ ...ok, builds: [{ ...ok.builds[0], weapons: [45, 45] }, ...ok.builds.slice(1)] }));
  refused(() => tournamentConfig({ ...ok, builds: [{ ...ok.builds[0], nom: "a\nb" }, ...ok.builds.slice(1)] }));
  refused(() => tournamentConfig({ ...ok, profils: [{ nom: "X", poids: { ...poids(), attack: "1}); evil(" } }] }));
  refused(() => tournamentConfig({ ...ok, profils: [{ nom: "X", poids: { attack: "normal" } }] }));
  refused(() => tournamentConfig({ ...ok, adversaires: [{ build: "Inconnu", profil: "Equilibre" }] }));
  refused(() => tournamentConfig({ ...ok, adversaires: [ok.adversaires[0], ok.adversaires[0]] }));
  // Champs inattendus ignorés.
  const c = tournamentConfig({ ...ok, taches: 9999, builds: ok.builds.map((b) => ({ ...b, ai: "x", skin: 7 })) });
  assert.ok(!("ai" in c.builds[0]) && !("taches" in c));
});

test("plan : chaque candidat contre chaque adversaire à chaque graine, même graine et même camp, tâches de 5", () => {
  const c = tournamentConfig({ ...defaultConfig(presets), graines: 3 });
  const ais = c.profils.map((_, i) => `Banc/Profil_${i}.ts`);
  const plan = tournamentPlan(c, ais, [11, 22, 33]);
  const all = plan.flat();
  assert.strictEqual(all.length, tournamentFights(c));
  assert.strictEqual(plan.length, Math.ceil(all.length / T_FIGHTS_PER_TASK));
  assert.ok(plan.every((t, i) => t.length <= T_FIGHTS_PER_TASK && t.every((f, j) => f.cle === `t${i}-c${j}` && f.tache === i)));
  assert.strictEqual(new Set(all.map((f) => `${f.b}|${f.p}|${f.a}|${f.g}`)).size, all.length);
  for (const f of all) {
    assert.strictEqual(f.scenario.random_seed, [11, 22, 33][f.g]);
    assert.strictEqual(f.camp, f.g % 2 === 0 ? 1 : 2);
    const us = f.scenario.entities[f.camp - 1][0], them = f.scenario.entities[2 - f.camp][0];
    assert.strictEqual(us.name, "Candidat");
    assert.strictEqual(us.ai, ais[f.p]);
    assert.strictEqual(us.strength, c.builds[f.b].strength);
    assert.deepStrictEqual(us.weapons, c.builds[f.b].weapons);
    assert.ok(!("nom" in us));
    const rival = c.adversaires[f.a];
    assert.strictEqual(them.ai, ais[c.profils.findIndex((p) => p.nom === rival.profil)]);
    assert.strictEqual(them.magic, c.builds.find((b) => b.nom === rival.build).magic);
    assert.deepStrictEqual([us.team, them.team], [f.camp, 3 - f.camp]);
  }
  // Graines rangées en blocs : les premières tâches ne portent que la graine 0.
  assert.ok(plan[0].every((f) => f.g === 0));
  assert.throws(() => tournamentPlan(c, ais, [1, 2]));
  assert.strictEqual(runBody("u", plan.length).overrides.taskCount, plan.length);
});

test("mesures : bilans par axe, score (nul = demi), miroirs à part ; combats non rendus ignorés", () => {
  const c = {
    builds: [{ nom: "F" }, { nom: "M" }], profils: [{ nom: "A" }, { nom: "B" }],
    adversaires: [{ build: "F", profil: "A" }, { build: "M", profil: "B" }],
  };
  const plan = [], rows = [];
  let n = 0;
  for (let g = 0; g < 2; g++) for (let b = 0; b < 2; b++) for (let p = 0; p < 2; p++) for (let a = 0; a < 2; a++) {
    const cle = `t${n >> 2}-c${n & 3}`;
    plan.push([cle, b, p, a, g]);
    // Le build F gagne toujours, le build M fait nul contre l'adversaire 0 et perd contre l'adversaire 1.
    rows.push([cle, b === 0 ? "n" : a === 0 ? "l" : "e", 10 + n, b === 0 ? 50 : -20, 1000, 0]);
    n++;
  }
  rows[rows.length - 1] = [rows[rows.length - 1][0], null, null, null, null, 1]; // échec du moteur
  const m = tournamentMeasures(plan, rows, c);
  const F = m.builds.find((x) => x.b === 0), M = m.builds.find((x) => x.b === 1);
  // Miroirs écartés : F·A contre l'adversaire 0 (2 graines), M·B contre l'adversaire 1 (2 graines, dont l'échec).
  assert.deepStrictEqual([F.r, F.v, F.d, F.n, F.score, F.marge], [6, 6, 0, 0, 100, 50]);
  assert.deepStrictEqual([M.r, M.v, M.d, M.n, M.score], [6, 0, 2, 4, 33.3]);
  assert.deepStrictEqual([m.miroirs.r, m.miroirs.v], [3, 2]);
  assert.strictEqual(m.candidats.length, 4);
  assert.strictEqual(m.buildAdversaire.find((x) => x.b === 1 && x.a === 0).n, 4);
  assert.strictEqual(m.profilAdversaire.length, 4);
  const p = tournamentProgress([{ etat: "fini", vcpuS: 100, memMo: 3000, nonJoues: 1 }, { etat: "en_cours", vcpuS: 50, memMo: 4000 }, { etat: null }], rows, 16);
  assert.deepStrictEqual([p.attendus, p.rendus, p.echecsMoteur, p.nonJoues, p.tachesCloses, p.taches, p.vcpuSecondes, p.memoireMaxMo], [16, 15, 1, 1, 1, 3, 150, 4000]);
  assert.strictEqual(tournamentMeasures(plan, [], c).builds.length, 0);
});

test("ligne compacte d'un combat et délai d'un tournoi", () => {
  const c = { cle: "t0-c0", vainqueur: "nul", tours: 64, ms: 1234, pv: { nous: 50, eux: 100 }, pvMax: { nous: 100, eux: 100 }, exception: null };
  assert.deepStrictEqual(tournamentRow(c), ["t0-c0", "l", 64, -50, 1234, 0]);
  assert.deepStrictEqual(tournamentRow({ ...c, vainqueur: null, exception: "x", pv: null }), ["t0-c0", null, 64, null, 1234, 1]);
  assert.strictEqual(tournamentDeadlineMs(8), 75 * 60_000);
  assert.strictEqual(tournamentDeadlineMs(96), (12 * 60 + 15) * 60_000 > T_MAX_DEADLINE_MS ? T_MAX_DEADLINE_MS : (12 * 60 + 15) * 60_000);
  assert.strictEqual(tournamentDeadlineMs(200), T_MAX_DEADLINE_MS);
});

test("profil d'un tournoi : les neuf poids du gabarit réécrits, niveau inconnu refusé", () => {
  const repo = "../../Leekwars-AIs/src/";
  const real = fs.existsSync(`${repo}Tests/Test_Equilibre.ts`);
  const book = real ? fs.readFileSync(`${repo}Tests/Test_Equilibre.ts`, "utf8") : `const p = new LeekProfile({\n${WEIGHTS.map((k) => `\t${k}: ${k.replace(/[A-Z]/g, (m) => `_${m}`).toUpperCase()}.normal`).join(",\n")}\n})`;
  const levels = real ? weightLevels(fs.readFileSync(`${repo}Classes/Plannification/WeightLevels.ts`, "utf8"))
    : Object.fromEntries(WEIGHTS.map((k) => [k.replace(/[A-Z]/g, (m) => `_${m}`).toUpperCase(), ["normal", "fort"]]));
  const wanted = real
    ? { attack: "acharne", kill: "prioritaire", defense: "indifferent", shield: "inclus", selfHeal: "indifferent", allyHeal: "indifferent", allyBoost: "indifferent", progress: "fonceur", survival: "kamikaze" }
    : poids("fort");
  assert.deepStrictEqual(profileOf(variantSource(book, wanted, levels)), wanted);
  assert.throws(() => variantSource(book, { ...wanted, attack: "inexistant" }, levels), /niveau inconnu/);
});

test("réglage prêt « PT de Kassbi » : valide, builds candidats au même capital, adversaires seuls hors candidats", () => {
  const ready = readyConfigs([...presets, { nom: "Kassbi", poids: poids() }]);
  assert.deepStrictEqual(ready.map((r) => r.nom), ["PT de Kassbi", "Force contre mage"]);
  assert.strictEqual(readyConfigs([{ nom: "Kassbi", poids: poids() }, { nom: "Soigneur", poids: poids() }]).length, 1);
  assert.deepStrictEqual(readyConfigs(presets), []);
  const c = tournamentConfig(ready[0].config);
  assert.strictEqual(tournamentFights(c), 6 * 1 * 2 * 15);
  // B, C et D dépensent en plus les 15 points de capital libre de Kassbi.
  const [A, ...autres] = c.builds.filter((b) => !b.seul && !b.nom.startsWith("R ")).map(buildCapital);
  // E : même capital acheté ; l'écart de 10 vient des bonus de composants comptés dans des paliers moins chers.
  assert.deepStrictEqual(autres, [A + 15, A + 15, A + 15, A + 5]);
  const plan = tournamentPlan(c, c.profils.map((_, i) => `Banc/Profil_${i}.ts`), Array.from({ length: 15 }, (_, i) => i + 1)).flat();
  assert.strictEqual(plan.length, 180);
  assert.ok(plan.every((f) => f.b < 6 && f.p === 0));
  const them = plan.find((f) => f.a === 1).scenario.entities.flat().find((e) => e.name === "Adversaire");
  assert.deepStrictEqual([them.wisdom, them.ai, "seul" in them], [300, "Banc/Profil_1.ts", false]);
  assert.throws(() => tournamentConfig({ ...c, builds: c.builds.map((b) => ({ ...b, seul: true })) }), (e) => e instanceof HttpsError);
});

test("réglage prêt « Force contre mage » : un build candidat, six profils, un adversaire mage, 180 combats", () => {
  const ready = readyConfigs([...presets, { nom: "Kassbi", poids: poids() }]).find((r) => r.nom === "Force contre mage");
  const c = tournamentConfig(ready.config);
  assert.strictEqual(tournamentFights(c), 1 * 6 * 1 * 30);
  assert.deepStrictEqual(c.profils.map((p) => p.nom), ["Equilibre", "Fonceur", "Offensif", "Prudent", "Soigneur", "Kassbi"]);
  const plan = tournamentPlan(c, c.profils.map((_, i) => `Banc/Profil_${i}.ts`), Array.from({ length: 30 }, (_, i) => i + 1)).flat();
  assert.strictEqual(plan.length, 180);
  assert.ok(plan.every((f) => f.b === 0 && f.a === 0));
  const [us, them] = ["Candidat", "Adversaire"].map((n) => plan[0].scenario.entities.flat().find((e) => e.name === n));
  assert.deepStrictEqual([us.strength, us.tp, us.life, us.weapons, them.magic, them.ai], [330, 14, 1066, [277, 40, 60], 320, "Banc/Profil_0.ts"]);
});
