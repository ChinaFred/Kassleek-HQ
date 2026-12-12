/*
 * Sonde du moteur (`src/engineProbe.ts`, ADR-005) : validation de l'entrée, plafonds, plan des combats, corps de l'appel à
 * Cloud Run, validation des résultats des tâches et mesures. Fixtures : `moteur-entree.json` (entrée au format exact produite
 * par `probeInput`, petites IA écrites pour le test, build réel de Kassbi) ; `moteur-resultat-essai-0.json` (sortie réelle du
 * lanceur `moteur/` sur la tâche 0 de cette entrée) ; `moteur-resultat-kassbi-0.json` et `-2.json` (sorties réelles des tâches
 * 0 et 2 d'une entrée au code de Kassbi publié, commit 5060ce5, jouées hors Docker le 11 décembre 2026, 2 cœurs par tâche) ;
 * `moteur-resultat-horloge-avant.json` et `-apres.json` (lanceur et générateur corrigés, 3 combats de l'entrée de Kassbi,
 * 3 JVM sur 2 cœurs : horloge de production, puis relâchée par `entree.sh`).
 */
const test = require("node:test");
const assert = require("node:assert");
const { HttpsError } = require("firebase-functions/v2/https");
const {
  probeParams, taskOfKey, findArchiveLine, MAX_ARCHIVE_LINE, engineFiles, buildOf, probePlan, probeInput, runBody, runRefusal, executionState, checkTaskResult, median,
  probeMeasures, fightRows, pvMargin, controlPlan, controlMeasures, buildVariants, buildsPlan, buildMeasures, statCapital, statValue, BUILD_SEEDS, weightLevels, profileOf, variantSource, offensiveVariant, CONTROL_BASE_FIGHTS, TASKS, FIGHTS_PER_TASK, TASK_TIMEOUT_S, VCPU_PER_TASK, PROBE_FORMAT, RESULT_FORMAT, TEST_OPPONENTS,
  launchFailure, failurePlan, isOwnExecution, recentExecutions, cancelConfirmed, taskAlreadyExists, URL_TTL_MS, FOLLOW_DEADLINE_MS,
  MAX_RESULT_BYTES, RESULT_RANGE_HEADER, RESULT_RANGE,
} = require("../lib/engineProbe.js");
const entree = require("./fixtures/moteur-entree.json");
const essai0 = require("./fixtures/moteur-resultat-essai-0.json");
const kassbi0 = require("./fixtures/moteur-resultat-kassbi-0.json");
const kassbi2 = require("./fixtures/moteur-resultat-kassbi-2.json");
const horlogeAvant = require("./fixtures/moteur-resultat-horloge-avant.json");
const horlogeApres = require("./fixtures/moteur-resultat-horloge-apres.json");

const keysOf = (t) => entree.taches[t].map((c) => c.cle);

test("probeParams : leekId entier positif seulement ; taille et durée ne viennent jamais de l'appelant", () => {
  assert.deepStrictEqual(probeParams({ leekId: 136654 }), { leekId: 136654, mode: "sonde", config: null });
  assert.deepStrictEqual(probeParams({ leekId: 5, taches: 100, combats: 1000, timeout: 99999 }), { leekId: 5, mode: "sonde", config: null });
  assert.deepStrictEqual(probeParams({ leekId: 5, mode: "controle" }), { leekId: 5, mode: "controle", config: null });
  assert.strictEqual(probeParams({ leekId: 5, mode: "autre" }).mode, "sonde");
  for (const bad of [null, undefined, {}, { leekId: "5" }, { leekId: 0 }, { leekId: -3 }, { leekId: 1.5 }, { leekId: 2 ** 60 }, [5]]) {
    assert.throws(() => probeParams(bad), (e) => e instanceof HttpsError && e.code === "invalid-argument");
  }
});

test("plafonds écrits dans le code : 8 tâches × 5 combats, 2 vCPU, 60 min", () => {
  assert.strictEqual(TASKS, 8);
  assert.strictEqual(FIGHTS_PER_TASK, 5);
  assert.strictEqual(VCPU_PER_TASK, 2);
  assert.strictEqual(TASK_TIMEOUT_S, 3600);
  assert.deepStrictEqual(runBody("https://storage.googleapis.com/b/entree?sig=1"), {
    overrides: { containerOverrides: [{ env: [{ name: "ENTREE", value: "https://storage.googleapis.com/b/entree?sig=1" }] }], taskCount: 8, timeout: "3600s" },
  });
});

test("engineFiles : src/**/*.ts hors _oldLeekScript, DEPLOYED.ts gardé (le livre l'importe), liens et tailles refusés", () => {
  const blob = (path, size = 10, mode = "100644") => ({ path, type: "blob", mode, sha: "a".repeat(40), size });
  const files = engineFiles([
    { path: "src", type: "tree" }, { path: "src/Main", type: "tree" }, blob("src/Main/Kassbi_Book.ts"), blob("src/DEPLOYED.ts"),
    blob("src/_oldLeekScript/Vieux.ts"), blob("src/Brain/Notes.md"), blob("README.md"), blob("src/Tests/Test_Tank.ts"),
  ]);
  assert.deepStrictEqual(files.map((f) => f.path).sort(), ["DEPLOYED.ts", "Main/Kassbi_Book.ts", "Tests/Test_Tank.ts"]);
  assert.throws(() => engineFiles([blob("src/Main/Lien.ts", 10, "120000")]), /Lien symbolique/);
  assert.throws(() => engineFiles([blob("src/Main/Gros.ts", 2_000_000)]), /trop grande/);
  assert.throws(() => engineFiles([blob("src/../x.ts")]), /Chemin d'IA invalide/);
});

test("buildOf : caractéristiques et équipement du poireau (hors invocations), null si absent ou illisible", () => {
  const leek = {
    name: "Kassbi", summon: false, level: 98, life: 1091, tp: 10, mp: 7, strength: 290, agility: 70, frequency: 150, wisdom: 80,
    resistance: -20, science: 0, magic: 0, cores: 7, ram: 6, skin: 1,
    equipment: { weapons: [60, 277], chips: [6, 8], components: [{ template: 297 }, { template: 321 }] },
  };
  const fight = { data: { leeks: [{ ...leek, name: "Kassbi", summon: true, life: 1 }, leek, { name: "Autre" }] } };
  assert.deepStrictEqual(buildOf(fight, "Kassbi"), {
    level: 98, life: 1091, tp: 10, mp: 7, strength: 290, agility: 70, frequency: 150, wisdom: 80, resistance: -20, science: 0,
    magic: 0, cores: 7, ram: 6, weapons: [60, 277], chips: [6, 8], component_templates: [297, 321], skin: 1,
  });
  assert.strictEqual(buildOf(fight, "Absent"), null);
  assert.strictEqual(buildOf({ data: { leeks: [{ ...leek, life: "1091" }] } }, "Kassbi"), null);
  assert.strictEqual(buildOf({ data: { leeks: [{ ...leek, equipment: { weapons: [60], chips: ["x"] } }] } }, "Kassbi"), null);
  assert.strictEqual(buildOf(null, "Kassbi"), null);
});

test("probePlan : 8 × 5 combats, adversaires en rotation, camps alternés, deux jumeaux à la même graine dans deux tâches", () => {
  const build = buildOf({ data: { leeks: [{ name: "K", level: 1, life: 100, tp: 10, mp: 3, strength: 0, agility: 0, frequency: 0, wisdom: 0, resistance: 0, science: 0, magic: 0, cores: 1, ram: 1, equipment: { weapons: [], chips: [], components: [] } }] } }, "K");
  const seeds = Array.from({ length: 40 }, (_, i) => i + 1);
  const tests = TEST_OPPONENTS.map((name) => ({ name, ai: `Tests/${name}.ts` }));
  const plan = probePlan({ id: 42, name: "K", farmerId: 7, farmerName: "F", ai: "Main/K_Book.ts", build }, tests, seeds);
  assert.strictEqual(plan.length, TASKS);
  assert.ok(plan.every((t) => t.length === FIGHTS_PER_TASK));
  const all = plan.flat();
  assert.strictEqual(new Set(all.map((c) => c.cle)).size, 40);
  assert.deepStrictEqual(all.filter((c) => c.jumeau).map((c) => `${c.cle}:${c.jumeau}`), ["t0-c0:A", "t1-c0:B", "t2-c0:A", "t3-c0:B"]);
  assert.deepStrictEqual(plan[2][0].scenario, plan[0][0].scenario);
  assert.notStrictEqual(plan[2][0].scenario, plan[0][0].scenario);
  assert.deepStrictEqual(plan[0].slice(0, 4).map((c) => [c.adversaire, c.camp]), [["miroir", 1], ["Test_Offensif", 2], ["Test_Tank", 1], ["miroir", 2]]);
  for (const c of all) {
    const s = c.scenario;
    const us = s.entities[c.camp - 1][0], them = s.entities[2 - c.camp][0];
    assert.strictEqual(us.id, 42);
    assert.strictEqual(us.ai, "Main/K_Book.ts");
    assert.strictEqual(them.ai, c.adversaire === "miroir" ? "Main/K_Book.ts" : `Tests/${c.adversaire}.ts`);
    assert.strictEqual(us.team, c.camp);
    assert.strictEqual(s.max_turns, 64);
  }
  // Graines : une par combat, prises dans l'ordre ; jumeaux mis à part, toutes différentes.
  assert.strictEqual(plan[0][1].scenario.random_seed, 2);
  assert.strictEqual(plan[2][0].scenario.random_seed, 1);
  assert.throws(() => probePlan({ id: 42, name: "K", farmerId: 7, farmerName: "F", ai: "a", build }, tests, seeds.slice(1)), /graines/);
  assert.throws(() => probePlan({ id: 42, name: "K", farmerId: 7, farmerName: "F", ai: "a", build }, tests, [0, ...seeds.slice(1)]), /graines/);
});

test("probeInput : la fixture d'entrée a le format exact lu par moteur/lanceur", () => {
  assert.strictEqual(entree.format, PROBE_FORMAT);
  // Fixture relevée quand la sonde jouait 4 tâches × 10 combats : même format, autre découpage.
  assert.strictEqual(entree.taches.length, 4);
  assert.strictEqual(entree.sorties.length, entree.taches.length);
  assert.ok(entree.taches.every((t) => t.length === 10));
  assert.deepStrictEqual(Object.keys(entree.taches[0][0]).sort(), ["adversaire", "camp", "cle", "jumeau", "scenario"]);
  assert.ok(Object.keys(entree.sources).every((p) => /^[A-Za-z0-9_][\w./-]*\.ts$/.test(p) && !p.includes("..")));
  assert.throws(() => probeInput("x", "c", {}, [[]], []), /une adresse de sortie par tâche/);
});

test("runRefusal : job absent et droits manquants disent quoi faire", () => {
  assert.match(runRefusal(404, "Resource not found"), /n'existe pas encore.*rôles.*ADR-005/s);
  assert.match(runRefusal(403, "Permission denied"), /Développeur Cloud Run.*sur ce job/);
  assert.match(runRefusal(500, "boom"), /Cloud Run refuse \(500\) : boom/);
});

test("launchFailure : 4xx = refus net (rien créé) ; délai dépassé, réseau ou 5xx = lancement incertain", () => {
  for (const st of [400, 401, 403, 404, 409, 429]) assert.strictEqual(launchFailure(st), "refuse", String(st));
  for (const st of [0, 500, 502, 503, 504]) assert.strictEqual(launchFailure(st), "incertain", String(st));
});

test("failurePlan : place, verrou et recherche selon la phase et l'annulation confirmée", () => {
  // Rien lancé : place rendue, verrou levé.
  assert.deepStrictEqual(failurePlan("avant", false), { rendrePlace: true, leverVerrou: true, chercher: false });
  // Lancement incertain : place gardée, verrou jamais levé (il expire seul) ; recherche tant que l'annulation n'est pas confirmée.
  assert.deepStrictEqual(failurePlan("incertain", false), { rendrePlace: false, leverVerrou: false, chercher: true });
  assert.deepStrictEqual(failurePlan("incertain", true), { rendrePlace: false, leverVerrou: false, chercher: false });
  // Lancée puis abandonnée : verrou levé seulement si l'annulation est confirmée.
  assert.deepStrictEqual(failurePlan("lancee", true), { rendrePlace: false, leverVerrou: true, chercher: false });
  assert.deepStrictEqual(failurePlan("lancee", false), { rendrePlace: false, leverVerrou: false, chercher: true });
});

test("isOwnExecution et recentExecutions : seules les exécutions récentes du job, nom vérifié", () => {
  const job = "projects/p/locations/us-central1/jobs/kassleek-moteur";
  assert.ok(isOwnExecution(`${job}/executions/kassleek-moteur-abc12`, job));
  for (const bad of [null, 42, "", `${job}/executions/`, `${job}/executions/a/b`, `${job}/executions/a:cancel`, "projects/p/locations/us-central1/jobs/autre/executions/x"]) {
    assert.strictEqual(isOwnExecution(bad, job), false, String(bad));
  }
  const since = Date.parse("2026-12-11T12:00:00Z");
  const list = [
    { name: `${job}/executions/vieille`, createTime: "2026-12-11T11:00:00Z" },
    { name: `${job}/executions/marge`, createTime: "2026-12-11T11:59:30Z" },
    { name: `${job}/executions/finie`, createTime: "2026-12-11T12:00:05Z", completionTime: "2026-12-11T12:01:00Z" },
    { name: `${job}/executions/encours`, createTime: "2026-12-11T12:00:06Z" },
    { name: "projects/p/locations/us-central1/jobs/autre/executions/x", createTime: "2026-12-11T12:00:07Z" },
    { name: `${job}/executions/sansdate` },
  ];
  assert.deepStrictEqual(recentExecutions(list, since, job), [
    { name: `${job}/executions/marge`, finie: false },
    { name: `${job}/executions/finie`, finie: true },
    { name: `${job}/executions/encours`, finie: false },
  ]);
  assert.deepStrictEqual(recentExecutions(undefined, since, job), []);
});

test("cancelConfirmed : au moins une exécution trouvée, toutes annulées ou finies", () => {
  assert.strictEqual(cancelConfirmed({ recentes: 0, aAnnuler: 0, annulees: 0 }), false);
  assert.strictEqual(cancelConfirmed({ recentes: 1, aAnnuler: 0, annulees: 0 }), true);
  assert.strictEqual(cancelConfirmed({ recentes: 2, aAnnuler: 2, annulees: 2 }), true);
  assert.strictEqual(cancelConfirmed({ recentes: 2, aAnnuler: 2, annulees: 1 }), false);
});

test("taskAlreadyExists : tâche Cloud Tasks déjà en file (relevé rejoué) reconnue, autres erreurs non", () => {
  assert.ok(taskAlreadyExists({ code: "functions/task-already-exists" }));
  assert.ok(!taskAlreadyExists({ code: "functions/unavailable" }));
  assert.ok(!taskAlreadyExists(null));
});

test("délais cohérents : adresses signées au-delà d'une tâche, verrou au-delà du suivi ; écriture bornée", () => {
  assert.ok(URL_TTL_MS > TASK_TIMEOUT_S * 1000);
  assert.ok(FOLLOW_DEADLINE_MS > TASK_TIMEOUT_S * 1000);
  assert.strictEqual(RESULT_RANGE_HEADER, "x-goog-content-length-range");
  assert.strictEqual(RESULT_RANGE, `0,${MAX_RESULT_BYTES}`);
  // Le lanceur envoie la même plage (constante en dur dans Sonde.java).
  const sonde = require("node:fs").readFileSync(require("node:path").join(__dirname, "../../moteur/lanceur/src/com/kassleek/moteur/Sonde.java"), "utf8");
  assert.match(sonde, new RegExp(`PLAGE_SORTIE = "${RESULT_RANGE}"`));
  assert.ok(essai0.format && JSON.stringify(essai0).length < MAX_RESULT_BYTES);
});

test("executionState : terminée à completionTime, compteurs bornés", () => {
  assert.deepStrictEqual(executionState({ runningCount: 3, succeededCount: 1 }), { finie: false, reussies: 1, echouees: 0, annulees: 0, enCours: 3 });
  assert.deepStrictEqual(executionState({ completionTime: "2026-12-11T12:00:00Z", succeededCount: 3, failedCount: 1, runningCount: -2 }),
    { finie: true, reussies: 3, echouees: 1, annulees: 0, enCours: 0 });
  assert.strictEqual(executionState(null).finie, false);
});

test("checkTaskResult : sorties réelles du lanceur acceptées, champs bornés", () => {
  for (const [raw, t, keys] of [[essai0, 0, keysOf(0)], [kassbi0, 0, keysOf(0)], [kassbi2, 2, keysOf(2)]]) {
    const r = checkTaskResult(raw, t, keys);
    assert.ok("result" in r, JSON.stringify(r));
    assert.strictEqual(r.result.etat, "fini");
    assert.strictEqual(r.result.combats.length, 10);
    assert.ok(r.result.combats.every((c) => ["nous", "eux", "nul"].includes(c.vainqueur) && c.exception === null && /^[0-9a-f]{64}$/.test(c.empreinte)));
    assert.ok(r.result.memoire.picRssMo > 0);
  }
  // Sortie du lanceur avec transpilation préalable (fixture d'essai) ; sorties réelles produites avant cette étape : null.
  assert.deepStrictEqual(checkTaskResult(essai0, 0, keysOf(0)).result.transpilation, { ms: essai0.transpilationMs, fichiers: 5, echecs: 0 });
  assert.deepStrictEqual(checkTaskResult(kassbi0, 0, keysOf(0)).result.transpilation, { ms: null, fichiers: null, echecs: null });
});

test("checkTaskResult : refuse un autre format ou une autre tâche ; écarte les combats imprévus et doublés ; coupe les textes", () => {
  assert.match(checkTaskResult(null, 0, []).error, /illisible/);
  assert.match(checkTaskResult({ ...essai0, format: "x" }, 0, keysOf(0)).error, /format/);
  assert.match(checkTaskResult(essai0, 1, keysOf(1)).error, /autre tâche/);
  assert.match(checkTaskResult({ ...essai0, etat: "piraté" }, 0, keysOf(0)).error, /état/);
  const c0 = essai0.combats[0];
  const raw = {
    ...essai0, erreur: "x".repeat(5000),
    combats: [c0, c0, { ...c0, cle: "t9-c9" }, { ...c0, cle: "t0-c1", vainqueur: "moi", exception: "\u0000boom", empreinte: "zz", tours: 1e9 }],
  };
  const r = checkTaskResult(raw, 0, keysOf(0)).result;
  assert.deepStrictEqual(r.combats.map((c) => c.cle), ["t0-c0", "t0-c1"]);
  assert.strictEqual(r.combats[1].vainqueur, null);
  assert.strictEqual(r.combats[1].empreinte, null);
  assert.strictEqual(r.combats[1].tours, null);
  assert.strictEqual(r.combats[1].exception, "boom");
  assert.strictEqual(r.erreur.length, 300);
});

test("median : impair, pair, vide", () => {
  assert.strictEqual(median([3, 1, 2]), 2);
  assert.strictEqual(median([4, 1, 3, 2]), 2.5);
  assert.strictEqual(median([]), null);
});

/** Tâche de test : `ms` par combat (le premier porte la transpilation), jumeau facultatif sur le premier. */
function task(t, ms, { jumeau = null, empreinte = "a".repeat(64), coupures = 0, horloge = null, debut = 10_000, fin = 70_000, transpilation = null } = {}) {
  return {
    transpilation: { ms: transpilation, fichiers: transpilation === null ? null : 136, echecs: transpilation === null ? null : 0 },
    horlogeTourMs: horloge === null ? null : 60_000,
    tache: t, etat: "fini", erreur: null, debutTacheMs: 1_800_000_000_000 + debut, jvmPretMs: 1_800_000_000_000 + debut + 2000,
    finMs: fin === null ? null : 1_800_000_000_000 + fin, vcpu: 2, memoire: { picRssMo: 1000 + t, picConteneurMo: t === 3 ? 3500 : null },
    combats: ms.map((x, j) => ({
      cle: `t${t}-c${j}`, adversaire: "miroir", camp: 1, jumeau: j === 0 ? jumeau : null, graine: 1, vainqueur: j % 3 === 2 ? "eux" : "nous",
      tours: 10, ms: x, ops: { nous: 1, eux: 1 }, coupures: { nous: j === 1 ? coupures : 0, eux: 0 }, erreurs: { nous: 0, eux: 0 },
      // horloge null : image antérieure au correctif de l'horloge (coupures non distinguées).
      coupuresHorloge: horloge === null ? null : { nous: 0, eux: j === 0 ? horloge : 0 },
      tourMaxMs: { nous: horloge === null ? null : 1000 * (j + 1), eux: null },
      exception: null, empreinte: j === 0 ? empreinte : "b".repeat(64),
    })),
  };
}

test("probeMeasures : rendus, durées hors premier combat, transpilation, mémoire, démarrage, vCPU-s, coupures, même graine", () => {
  const launched = 1_800_000_000_000;
  const tasks = [
    task(0, [40_000, 10_000, 12_000, 14_000], { jumeau: "A" }),
    task(1, [30_000, 10_000], { jumeau: "B", coupures: 2 }),
    task(2, [41_000, 11_000, 13_000], { jumeau: "A" }),
    null,
  ];
  const m = probeMeasures(tasks, launched, launched + 100_000);
  assert.strictEqual(m.attendus, 40);
  assert.strictEqual(m.rendus, 9);
  assert.deepStrictEqual(m.bilan, { victoires: 7, defaites: 2, nuls: 0 });
  assert.deepStrictEqual(m.dureeCombatMs, { mediane: 11_500, max: 14_000, n: 6 });
  assert.deepStrictEqual(m.transpilationMs, { mediane: 28_000, max: 29_000, n: 3 });
  assert.strictEqual(m.memoireMaxMo, 1002);
  assert.deepStrictEqual(m.demarrageTacheMs, { mediane: 10_000, max: 10_000, n: 3 });
  assert.deepStrictEqual(m.demarrageJvmMs, { mediane: 2000, max: 2000, n: 3 });
  assert.strictEqual(m.vcpuSecondes, 3 * 60 * 2);
  assert.strictEqual(m.coupures, 2);
  assert.strictEqual(m.combatsCoupes, 1);
  // Tâches d'avant le correctif : coupures à l'horloge non distinguées.
  assert.strictEqual(m.coupuresHorloge, null);
  assert.strictEqual(m.combatsCoupesHorloge, null);
  assert.strictEqual(m.tourMaxMs, null);
  // Jumeau B sans sa paire (tâche 3 absente) : verdict en attente.
  assert.deepStrictEqual(m.memeGraine, { paires: 2, comparees: 1, identiques: 1, verdict: null });

  const full = [...tasks.slice(0, 3), task(3, [31_000, 9_000], { jumeau: "B", fin: null })];
  const done = probeMeasures(full, launched, launched + 100_000);
  assert.deepStrictEqual(done.memeGraine, { paires: 2, comparees: 2, identiques: 2, verdict: true });
  assert.strictEqual(done.memoireMaxMo, 3500);
  // Tâche sans fin : durée comptée jusqu'à maintenant.
  assert.strictEqual(done.vcpuSecondes, 3 * 60 * 2 + 90 * 2);

  // Transpilation mesurée par le lanceur : prise telle quelle, sans estimation.
  const measured = probeMeasures([task(0, [40_000, 10_000], { transpilation: 6_000 }), task(1, [30_000, 10_000], { transpilation: 8_000 })], launched, launched);
  assert.deepStrictEqual(measured.transpilationMs, { mediane: 7_000, max: 8_000, n: 2 });
  assert.strictEqual(measured.echecsTranspilation, 0);

  const differ = [...tasks.slice(0, 2), task(2, [41_000, 11_000], { jumeau: "A", empreinte: "c".repeat(64) }), task(3, [31_000, 9_000], { jumeau: "B" })];
  assert.deepStrictEqual(probeMeasures(differ, launched, launched).memeGraine, { paires: 2, comparees: 2, identiques: 1, verdict: false });
  // Une paire différente suffit : « non » est définitif, sans attendre la seconde paire.
  assert.deepStrictEqual(probeMeasures([...differ.slice(0, 3), null], launched, launched).memeGraine, { paires: 2, comparees: 1, identiques: 0, verdict: false });
});

// Fait observé le 2026-12-11 (deux JVM en parallèle, 2 cœurs chacune) : le jumeau A rejoué par la tâche 2 a subi une
// coupure (too_much_ops) absente de la tâche 0 ; 64 tours et nul au lieu de 11 tours et victoire. Le chien de garde au
// temps du moteur rend la même graine non reproductible sous charge : la sonde doit le montrer, pas le masquer.
test("probeMeasures : coupures au budget d'opérations et à l'horloge comptées à part ; tour le plus long, garde-fou", () => {
  const launched = 1_800_000_000_000;
  const tasks = [task(0, [40_000, 10_000], { coupures: 1, horloge: 0 }), task(1, [30_000, 10_000, 9_000], { horloge: 2 }), null, null];
  const m = probeMeasures(tasks, launched, launched);
  assert.strictEqual(m.coupures, 1);
  assert.strictEqual(m.combatsCoupes, 1);
  assert.strictEqual(m.coupuresHorloge, 2);
  assert.strictEqual(m.combatsCoupesHorloge, 1);
  assert.strictEqual(m.tourMaxMs, 3000);
  assert.strictEqual(m.horlogeTourMs, 60_000);
  assert.deepStrictEqual(fightRows(tasks).map((r) => [r.coupures, r.coupuresHorloge]), [[0, 0], [1, 0], [0, 2], [0, 0], [0, 0]]);
  // Une tâche d'une image antérieure suffit à ne plus distinguer : pas de zéro trompeur.
  const mixed = probeMeasures([tasks[0], task(1, [30_000])], launched, launched);
  assert.strictEqual(mixed.coupuresHorloge, null);
  assert.strictEqual(fightRows([task(1, [30_000])])[0].coupuresHorloge, null);
});

test("checkTaskResult : coupures à l'horloge, tour le plus long et garde-fou lus et bornés ; absents → null", () => {
  const c0 = essai0.combats[0];
  const raw = {
    ...essai0, horlogeTourMs: 60_000,
    combats: [{ ...c0, coupuresHorloge: { nous: 1, eux: 0 }, tourMaxMs: { nous: 4200, eux: -5 } }, { ...c0, cle: "t0-c1", coupuresHorloge: "beaucoup" }],
  };
  const r = checkTaskResult(raw, 0, keysOf(0)).result;
  assert.strictEqual(r.horlogeTourMs, 60_000);
  assert.deepStrictEqual(r.combats[0].coupuresHorloge, { nous: 1, eux: 0 });
  assert.deepStrictEqual(r.combats[0].tourMaxMs, { nous: 4200, eux: null });
  assert.strictEqual(r.combats[1].coupuresHorloge, null);
  assert.deepStrictEqual(r.combats[1].tourMaxMs, { nous: null, eux: null });
  assert.strictEqual(checkTaskResult(essai0, 0, keysOf(0)).result.horlogeTourMs, null);
});

test("probeMeasures sur les sorties réelles : jumeau A divergent après une coupure → « non »", () => {
  const t0 = checkTaskResult(kassbi0, 0, keysOf(0)).result;
  const t2 = checkTaskResult(kassbi2, 2, keysOf(2)).result;
  const m = probeMeasures([t0, null, t2, null], t0.debutTacheMs, t0.finMs);
  assert.strictEqual(m.rendus, 20);
  assert.deepStrictEqual(m.memeGraine, { paires: 2, comparees: 1, identiques: 0, verdict: false });
  assert.strictEqual(m.coupures, 1);
  assert.strictEqual(m.combatsCoupes, 1);
  assert.ok(m.transpilationMs.n === 2 && m.transpilationMs.mediane > 0);
  assert.strictEqual(fightRows([t0]).length, 10);
  assert.ok(fightRows([t0]).every((r) => !("empreinte" in r) && !("graine" in r)));
});

// Fait observé le 2026-12-11 (3 JVM sur 2 cœurs, mêmes 3 combats) : à l'horloge de production (5 s par tour), chaque combat
// est coupé à l'horloge, jamais au budget d'opérations, et diverge ; horloge relâchée (60 s), aucune coupure et les combats
// rendent exactement ceux de la tâche 0 jouée sans charge (empreinte des actions et opérations).
test("sorties réelles du correctif de l'horloge : coupures à l'horloge distinguées, puis supprimées ; combats reproduits", () => {
  const keys = ["t0-c0", "t0-c6", "t2-c2"];
  const avant = checkTaskResult(horlogeAvant, 0, keys).result;
  const apres = checkTaskResult(horlogeApres, 0, keys).result;
  const ma = probeMeasures([avant, null, null, null], avant.debutTacheMs, avant.finMs);
  assert.deepStrictEqual([ma.coupures, ma.coupuresHorloge, ma.combatsCoupesHorloge, ma.erreursIA, ma.horlogeTourMs], [0, 17, 3, 0, 5000]);
  const mp = probeMeasures([apres, null, null, null], apres.debutTacheMs, apres.finMs);
  assert.deepStrictEqual([mp.coupures, mp.coupuresHorloge, mp.combatsCoupesHorloge, mp.erreursIA, mp.horlogeTourMs], [0, 0, 0, 0, 60_000]);
  assert.ok(mp.tourMaxMs > 5000 && mp.tourMaxMs < 60_000);
  const ref = checkTaskResult(kassbi0, 0, keysOf(0)).result.combats;
  for (const cle of ["t0-c0", "t0-c6"]) {
    const [a, b, r] = [avant, apres].map((t) => t.combats.find((c) => c.cle === cle)).concat(ref.find((c) => c.cle === cle));
    assert.notStrictEqual(a.empreinte, r.empreinte);
    assert.deepStrictEqual([b.empreinte, b.tours, b.vainqueur, b.ops], [r.empreinte, r.tours, r.vainqueur, r.ops]);
  }
});

test("format de sortie attendu par le serveur", () => {
  assert.strictEqual(RESULT_FORMAT, "moteur-sonde-resultat/1");
  assert.strictEqual(essai0.format, RESULT_FORMAT);
});

test("PV finaux : lus et bornés, marge en points, combats non joués comptés", () => {
  const combat = (pv, pvMax) => ({ cle: "t0-c0", adversaire: "miroir", camp: 1, graine: 5, vainqueur: "nous", tours: 9, ms: 1000, pv, pvMax });
  const lire = (pv, pvMax, nonJoues) => checkTaskResult({ format: RESULT_FORMAT, tache: 0, etat: "fini", nonJoues, combats: [combat(pv, pvMax)] }, 0, ["t0-c0"]).result;
  const r = lire({ nous: 600, eux: 0 }, { nous: 1000, eux: 1200 }, 2);
  assert.deepStrictEqual(r.combats[0].pv, { nous: 600, eux: 0 });
  assert.strictEqual(r.nonJoues, 2);
  assert.strictEqual(pvMargin(r.combats[0]), 60);
  assert.strictEqual(pvMargin({ ...r.combats[0], pv: { nous: 100, eux: 900 } }), -65);
  const m = probeMeasures([r], 1_800_000_000_000, 1_800_000_100_000);
  assert.strictEqual(m.nonJoues, 2);
  assert.deepStrictEqual(m.margePv, { mediane: 60, min: 60, max: 60, n: 1 });
  assert.strictEqual(fightRows([r])[0].margePv, 60);
  // Lanceur antérieur ou valeurs absurdes : pas de PV, pas de marge, rien de compté.
  for (const bad of [lire(undefined, undefined, undefined), lire({ nous: -1, eux: 3 }, { nous: 10, eux: 10 }, 99), lire({ nous: "x", eux: 1 }, { nous: 0, eux: 0 }, -1)]) {
    assert.strictEqual(pvMargin(bad.combats[0]), null);
    assert.strictEqual(bad.nonJoues, null);
  }
});

test("mémoire gagnée par combat : médiane des tâches, null sans deux relevés", () => {
  const tache = (t, rss) => checkTaskResult({ format: RESULT_FORMAT, tache: t, etat: "fini", combats: rss.map((rssMo, j) => ({ cle: `t${t}-c${j}`, vainqueur: "nous", tours: 5, ms: 1000, rssMo })) }, t, rss.map((_, j) => `t${t}-c${j}`)).result;
  assert.strictEqual(probeMeasures([tache(0, [1000, 1300, 1600]), tache(1, [900, 1000])], 1_800_000_000_000, 1_800_000_100_000).memoireParCombatMo, 200);
  assert.strictEqual(probeMeasures([tache(0, [1000]), tache(1, ["x", -5])], 1_800_000_000_000, 1_800_000_100_000).memoireParCombatMo, null);
});

const LEVELS_SRC = "export const ATTACK = {\n\tnul: 0,\n\tprincipal: 1,\n\toffensif: 1.3,\n\tacharne: 1.6\n} as const\n\nexport const PROGRESS = {\n\taucun: 0,\n\tpresse: 2,\n\tfonceur: 3\n} as const\n\nexport const KILL = {\n\tfort: 1\n} as const\n";
const BOOK = "import { x } from \"../Brain/x.js\"\nconst leekProfile = new LeekProfile({\n\tattack: ATTACK.offensif,\n\tkill: KILL.fort,\n\tprogress: PROGRESS.presse\n})\nconst bulbProfile = new LeekProfile(BULB_WEIGHTS)\n";

test("variante de profil : niveaux lus dans WeightLevels, seul un poids déclaré change, vers un niveau nommé", () => {
  const levels = weightLevels(LEVELS_SRC);
  assert.deepStrictEqual(levels, { ATTACK: ["nul", "principal", "offensif", "acharne"], PROGRESS: ["aucun", "presse", "fonceur"], KILL: ["fort"] });
  assert.deepStrictEqual(profileOf(BOOK), { attack: "offensif", kill: "fort", progress: "presse" });
  const changes = offensiveVariant(BOOK, levels);
  assert.deepStrictEqual(changes, { attack: "acharne", progress: "fonceur" });
  const v = variantSource(BOOK, changes, levels);
  assert.strictEqual(v, BOOK.replace("ATTACK.offensif", "ATTACK.acharne").replace("PROGRESS.presse", "PROGRESS.fonceur"));
  assert.deepStrictEqual(profileOf(v), { attack: "acharne", kill: "fort", progress: "fonceur" });
  // Déjà au plus haut : rien à pousser.
  assert.throws(() => offensiveVariant(v, levels), /déjà au niveau le plus haut/);
  // Texte libre, niveau d'une autre table, poids absent du livre ou inconnu, livre sans profil : refusés.
  assert.throws(() => variantSource(BOOK, { attack: "acharne }); evil(" }, levels), /niveau inconnu/);
  assert.throws(() => variantSource(BOOK, { attack: "fonceur" }, levels), /niveau inconnu/);
  assert.throws(() => variantSource(BOOK, { survival: "vital" }, { ...levels, SURVIVAL: ["vital"] }), /ne déclare pas/);
  assert.throws(() => variantSource(BOOK, { ruse: "x" }, levels), /poids inconnu/);
  assert.throws(() => variantSource("turn()", { attack: "acharne" }, levels), /profil illisible/);
  assert.strictEqual(profileOf("turn()"), null);
});

test("controlPlan : 32 témoins (miroir et soigneur alternés), 8 rejeux de la variante à la même graine et au même camp", () => {
  const build = buildOf({ data: { leeks: [{ name: "K", level: 1, life: 100, tp: 10, mp: 3, strength: 0, agility: 0, frequency: 0, wisdom: 0, resistance: 0, science: 0, magic: 0, cores: 1, ram: 1, equipment: { weapons: [], chips: [], components: [] } }] } }, "K");
  const ours = { id: 42, name: "K", farmerId: 7, farmerName: "F", ai: "Main/K_Book.ts", build };
  const seeds = Array.from({ length: CONTROL_BASE_FIGHTS }, (_, i) => 100 + i);
  const plan = controlPlan(ours, { name: "Test_Soigneur", ai: "Tests/Test_Soigneur.ts" }, { name: "offensif", ai: "Banc/V.ts" }, seeds);
  assert.strictEqual(plan.length, TASKS);
  assert.ok(plan.every((t, i) => t.length === FIGHTS_PER_TASK && t.every((c, j) => c.cle === `t${i}-c${j}` && c.tache === i)));
  const all = plan.flat();
  const base = all.filter((c) => c.variante === "temoin"), variants = all.filter((c) => c.variante === "offensif");
  assert.deepStrictEqual([base.length, variants.length], [32, 8]);
  assert.deepStrictEqual([base.filter((c) => c.adversaire === "miroir").length, base.filter((c) => c.camp === 1).length], [16, 16]);
  assert.strictEqual(base.filter((c) => c.adversaire === "miroir" && c.camp === 1).length, 8);
  for (const v of variants) {
    const b = base.find((c) => c.paire === v.paire);
    assert.deepStrictEqual([b.adversaire, b.camp, b.scenario.random_seed], ["Test_Soigneur", v.camp, v.scenario.random_seed]);
    const us = v.scenario.entities[v.camp - 1][0], usBase = b.scenario.entities[b.camp - 1][0];
    assert.deepStrictEqual([us.ai, usBase.ai, us.id], ["Banc/V.ts", "Main/K_Book.ts", 42]);
    assert.deepStrictEqual(v.scenario.entities[2 - v.camp][0], b.scenario.entities[2 - b.camp][0]);
  }
  assert.throws(() => controlPlan(ours, { name: "S", ai: "s" }, { name: "o", ai: "v" }, seeds.slice(1)), /graines/);
});

test("controlMeasures : groupes, avantage du premier camp en miroir, paires variante contre témoin", () => {
  const plan = [
    { cle: "t0-c0", adversaire: "miroir", camp: 1, variante: "temoin", paire: 0 },
    { cle: "t0-c1", adversaire: "miroir", camp: 2, variante: "temoin", paire: 2 },
    { cle: "t0-c2", adversaire: "Test_Soigneur", camp: 1, variante: "temoin", paire: 1 },
    { cle: "t0-c3", adversaire: "Test_Soigneur", camp: 1, variante: "offensif", paire: 1 },
    { cle: "t0-c4", adversaire: "Test_Soigneur", camp: 2, variante: "offensif", paire: 3 },
  ];
  const f = (cle, vainqueur, nous, eux, e) => ({ cle, vainqueur, tours: vainqueur === "nul" ? 64 : 20, ms: 1, pv: { nous, eux }, pvMax: { nous: 1000, eux: 1000 }, empreinte: e.repeat(64) });
  const r = checkTaskResult({ format: RESULT_FORMAT, tache: 0, etat: "fini", combats: [
    f("t0-c0", "nous", 500, 0, "a"), f("t0-c1", "nous", 300, 0, "b"), f("t0-c2", "nul", 800, 900, "c"), f("t0-c3", "nous", 600, 0, "d"), f("t0-c4", "eux", 0, 100, "e"),
  ] }, 0, plan.map((p) => p.cle)).result;
  const m = controlMeasures([r, null], plan);
  assert.deepStrictEqual(m.groupes.temoinMiroir, { rendus: 2, victoires: 2, defaites: 0, nuls: 0, margeMediane: 40, toursMedians: 20 });
  assert.deepStrictEqual(m.groupes.temoinSoigneur, { rendus: 1, victoires: 0, defaites: 0, nuls: 1, margeMediane: -10, toursMedians: 64 });
  assert.strictEqual(m.groupes.varianteSoigneur.rendus, 2);
  assert.deepStrictEqual(m.miroir, { camp1: 1, decides: 2 });
  assert.deepStrictEqual(m.paires, { comparees: 1, differents: 1, meilleures: 1, moinsBonnes: 0, egales: 0, ecartMoyen: 70 });
  assert.deepStrictEqual(controlMeasures([null], plan).paires, { comparees: 0, differents: 0, meilleures: 0, moinsBonnes: 0, egales: 0, ecartMoyen: null });
});

test("builds : capital d'une caractéristique, variantes magie et mixte au même capital, objets échangés à nombre égal", () => {
  assert.deepStrictEqual([0, 200, 330, 400, 500, 660].map(statCapital), [0, 100, 230, 300, 500, 880]);
  for (const v of [0, 37, 200, 215, 330, 400, 520, 700]) assert.strictEqual(statValue(statCapital(v)), v);
  const base = { level: 101, life: 1400, tp: 10, mp: 6, strength: 330, agility: 60, frequency: 100, wisdom: 120, resistance: -30, science: 0, magic: 0, cores: 3, ram: 6, weapons: [45, 277, 60], chips: [8, 6, 73, 30, 10, 144], component_templates: [], skin: 1 };
  const [magie, mixte] = buildVariants(base);
  assert.deepStrictEqual([magie.nom, magie.build.strength, magie.build.magic, magie.build.weapons, magie.build.chips], ["magie", 0, 330, [46, 39, 60], [97, 6, 73, 30, 10, 144]]);
  assert.deepStrictEqual([mixte.nom, mixte.build.strength, mixte.build.magic, mixte.build.weapons], ["mixte", 215, 215, [46, 45, 60]]);
  assert.ok(statCapital(215) * 2 <= statCapital(330));
  assert.deepStrictEqual(base.weapons, [45, 277, 60]);
  // Autre équipement : même nombre d'objets, les premiers cèdent la place.
  const other = buildVariants({ ...base, weapons: [1, 2], chips: [5] })[0].build;
  assert.deepStrictEqual([other.weapons, other.chips], [[46, 39], [97]]);
  assert.throws(() => buildVariants({ ...base, level: 52 }), /niveau 90/);
  assert.throws(() => buildVariants({ ...base, strength: 0 }), /pas assez de force/);
});

test("buildsPlan : 8 graines contre le soigneur (témoin et variantes), 8 en duel contre le build en ligne ; buildMeasures", () => {
  const base = { level: 101, life: 1400, tp: 10, mp: 6, strength: 330, agility: 0, frequency: 100, wisdom: 0, resistance: 0, science: 0, magic: 0, cores: 3, ram: 6, weapons: [45, 277, 60], chips: [8], component_templates: [], skin: 1 };
  const ours = { id: 42, name: "K", farmerId: 7, farmerName: "F", ai: "Main/K_Book.ts", build: base };
  const variants = buildVariants(base);
  const plan = buildsPlan(ours, { name: "Test_Soigneur", ai: "Tests/Test_Soigneur.ts" }, variants, Array.from({ length: BUILD_SEEDS }, (_, i) => 50 + i));
  const all = plan.flat();
  assert.ok(plan.length === TASKS && plan.every((t) => t.length === FIGHTS_PER_TASK));
  const count = (v, a) => all.filter((c) => c.variante === v && c.adversaire === a).length;
  assert.deepStrictEqual([count("temoin", "Test_Soigneur"), count("magie", "Test_Soigneur"), count("mixte", "Test_Soigneur"), count("magie", "miroir"), count("mixte", "miroir"), count("temoin", "miroir")], [8, 8, 8, 8, 8, 0]);
  for (const c of all) {
    const us = c.scenario.entities[c.camp - 1][0], them = c.scenario.entities[2 - c.camp][0];
    assert.deepStrictEqual([us.id, us.ai, them.strength, them.magic, them.weapons], [42, "Main/K_Book.ts", 330, 0, [45, 277, 60]]);
    assert.strictEqual(us.magic, c.variante === "magie" ? 330 : c.variante === "mixte" ? 215 : 0);
    const same = all.filter((o) => o.paire === c.paire);
    assert.ok(same.every((o) => o.scenario.random_seed === c.scenario.random_seed && o.camp === c.camp && o.adversaire === c.adversaire));
  }
  assert.throws(() => buildsPlan(ours, { name: "S", ai: "s" }, variants.slice(1), Array.from({ length: BUILD_SEEDS }, (_, i) => 50 + i)), /variantes/);
  const rows = [
    { cle: "t0-c0", adversaire: "Test_Soigneur", variante: "temoin", paire: 0 }, { cle: "t0-c1", adversaire: "Test_Soigneur", variante: "magie", paire: 0 },
    { cle: "t0-c2", adversaire: "miroir", variante: "magie", paire: 8 },
  ];
  const f = (cle, vainqueur, nous, eux) => ({ cle, vainqueur, tours: 30, ms: 1, pv: { nous, eux }, pvMax: { nous: 1000, eux: 1000 } });
  const r = checkTaskResult({ format: RESULT_FORMAT, tache: 0, etat: "fini", combats: [f("t0-c0", "nul", 500, 600), f("t0-c1", "nous", 400, 0), f("t0-c2", "eux", 0, 300)] }, 0, rows.map((p) => p.cle)).result;
  const m = buildMeasures([r], rows);
  assert.deepStrictEqual(m.groupes.map((g) => [g.variante, g.adversaire, g.victoires, g.defaites, g.nuls, g.margeMediane]), [["temoin", "Test_Soigneur", 0, 0, 1, -10], ["magie", "Test_Soigneur", 1, 0, 0, 40], ["magie", "miroir", 0, 1, 0, -30]]);
  assert.deepStrictEqual(m.paires, [{ variante: "magie", comparees: 1, meilleures: 1, moinsBonnes: 0, ecartMoyen: 50 }]);
});

test("archives : une adresse par tâche dans l'entrée, tâche lue dans la clé du combat", () => {
  const plan = [[{ cle: "t0-c0", tache: 0, adversaire: "x", camp: 1, jumeau: null, scenario: {} }]];
  assert.deepStrictEqual(probeInput("s", "c", {}, plan, ["o"], ["a"]).archives, ["a"]);
  assert.ok(!("archives" in probeInput("s", "c", {}, plan, ["o"])));
  assert.throws(() => probeInput("s", "c", {}, plan, ["o"], []));
  assert.strictEqual(taskOfKey("t12-c3"), 12);
  for (const bad of ["t1-c", "../t1-c0", "t1-c0/x", 5, null, "t99999-c0"]) assert.strictEqual(taskOfKey(bad), null);
});

test("archive : la ligne du combat est trouvée dans un flux découpé n'importe où ; ligne géante refusée", async () => {
  const text = ["t0-c0", "t0-c1", "t0-c10"].map((cle, i) => JSON.stringify({ cle, combat: { i, pad: "x".repeat(5000) } }) + "\n").join("");
  const cut = (n) => (async function* () { for (let i = 0; i < text.length; i += n) yield Buffer.from(text.slice(i, i + n)); })();
  for (const n of [1, 7, 4096, 1e6]) {
    assert.strictEqual((await findArchiveLine(cut(n), "t0-c1")).i, 1);
    assert.strictEqual((await findArchiveLine(cut(n), "t0-c10")).i, 2);
    assert.strictEqual(await findArchiveLine(cut(n), "t0-c2"), null);
  }
  const huge = (async function* () { yield Buffer.from('{"cle":"t0-c0",'); for (let i = 0; i < 40; i++) yield Buffer.alloc(1e6, 120); })();
  await assert.rejects(findArchiveLine(huge, "t0-c0"), /trop grand/);
  assert.ok(MAX_ARCHIVE_LINE < 40e6);
  // Une ligne géante qui n'est pas la bonne est sautée sans être gardée.
  const other = (async function* () { yield Buffer.from('{"cle":"t0-c9",'); for (let i = 0; i < 40; i++) yield Buffer.alloc(1e6, 120); yield Buffer.from('\n{"cle":"t0-c0","combat":{"ok":1}}\n'); })();
  assert.deepStrictEqual(await findArchiveLine(other, "t0-c0"), { ok: 1 });
});
