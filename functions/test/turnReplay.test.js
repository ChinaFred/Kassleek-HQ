/*
 * « Comparer avec la version actuelle » (`src/turnReplay.ts`) : lecture de l'artefact zip, validation et bornage du résultat
 * du workflow `rejeu-tour.yml` (sortie réelle : `fixtures/rejeu-55193168.json`, combat solo de Poireautecteur rejoué par le
 * commit 01b9066, 48 tours dont 5 divergents : 3, 6, 8, 37, 45), résumé pour la revue par Claude.
 */
const test = require("node:test");
const assert = require("node:assert");
const { crc32, deflateRawSync } = require("node:zlib");
const {
  readZipEntry, ZipError, checkTurnReplay, resultOfArtifact, replayForClaude, reviewInput, findRun, turnsParam, leekCandidates,
  dispatchRefusal, storedResult, MAX_JSON_BYTES, MAX_ZIP_BYTES, MAX_STORED_CHARS, CLAUDE_TURNS,
} = require("../lib/turnReplay.js");
const { HttpsError } = require("firebase-functions/v2/https");
const fixture = require("./fixtures/rejeu-55193168.json");

const FIGHT = 55193168;

/**
 * Archive zip fabriquée pour les tests. `descriptor` : en-tête local sans CRC ni tailles (bit 3), suivis d'un « data
 * descriptor » après les données, comme `actions/upload-artifact`. `size` : taille annoncée (par défaut, la vraie).
 */
function zipOf(entries) {
  const locals = [], centrals = [];
  let offset = 0;
  for (const e of entries) {
    const raw = Buffer.from(e.data);
    const data = e.method === 0 ? raw : deflateRawSync(raw);
    const name = Buffer.from(e.name);
    const crc = e.crc ?? crc32(raw);
    const size = e.size ?? raw.length;
    const flags = e.descriptor ? 8 : 0;
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(flags, 6);
    local.writeUInt16LE(e.method ?? 8, 8);
    local.writeUInt32LE(e.descriptor ? 0 : crc, 14);
    local.writeUInt32LE(e.descriptor ? 0 : data.length, 18);
    local.writeUInt32LE(e.descriptor ? 0 : size, 22);
    local.writeUInt16LE(name.length, 26);
    const parts = [local, name, data];
    if (e.descriptor) {
      const dd = Buffer.alloc(16);
      dd.writeUInt32LE(0x08074b50, 0);
      dd.writeUInt32LE(crc, 4);
      dd.writeUInt32LE(data.length, 8);
      dd.writeUInt32LE(size, 12);
      parts.push(dd);
    }
    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(flags, 8);
    central.writeUInt16LE(e.method ?? 8, 10);
    central.writeUInt32LE(crc, 16);
    central.writeUInt32LE(data.length, 20);
    central.writeUInt32LE(size, 24);
    central.writeUInt16LE(name.length, 28);
    central.writeUInt32LE(offset, 42);
    centrals.push(central, name);
    const block = Buffer.concat(parts);
    locals.push(block);
    offset += block.length;
  }
  const cd = Buffer.concat(centrals);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(cd.length, 12);
  eocd.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, cd, eocd]);
}

const json = JSON.stringify(fixture);

test("zip : l'entrée unique est lue, avec ou sans data descriptor, compressée ou stockée", () => {
  for (const descriptor of [false, true]) {
    const out = readZipEntry(zipOf([{ name: "resultat.json", data: json, descriptor }]), "resultat.json", MAX_JSON_BYTES);
    assert.strictEqual(out.toString("utf8"), json);
  }
  assert.strictEqual(readZipEntry(zipOf([{ name: "resultat.json", data: "{}", method: 0 }]), "resultat.json", 100).toString(), "{}");
});

test("zip : refus d'une archive à deux entrées, d'une entrée mal nommée, altérée ou illisible", () => {
  const two = zipOf([{ name: "resultat.json", data: "{}" }, { name: "autre.json", data: "{}" }]);
  assert.throws(() => readZipEntry(two, "resultat.json", 1000), (e) => e instanceof ZipError && /2 entrées/.test(e.message));
  assert.throws(() => readZipEntry(zipOf([{ name: "../resultat.json", data: "{}" }]), "resultat.json", 1000), /entrée « \.\.\/resultat\.json »/);
  assert.throws(() => readZipEntry(zipOf([{ name: "resultat.json", data: "{}", crc: 1 }]), "resultat.json", 1000), /CRC/);
  assert.throws(() => readZipEntry(zipOf([{ name: "resultat.json", data: "{}", size: 3 }]), "resultat.json", 1000), /2 octets, 3 annoncés/);
  assert.throws(() => readZipEntry(Buffer.from("pas un zip du tout, vraiment pas"), "resultat.json", 1000), ZipError);
  assert.throws(() => readZipEntry(Buffer.alloc(5), "resultat.json", 1000), ZipError);
});

test("zip : trop gros, annoncé ou réel (bombe), refusé sans tout décompresser", () => {
  const big = "x".repeat(MAX_JSON_BYTES + 1);
  assert.throws(() => readZipEntry(zipOf([{ name: "resultat.json", data: big }]), "resultat.json", MAX_JSON_BYTES), /contenu de 100001 octets, 100000 au plus/);
  // Taille annoncée petite, contenu réel de 10 Mo : la décompression s'arrête à la borne.
  const bomb = zipOf([{ name: "resultat.json", data: "0".repeat(10_000_000), size: 10 }]);
  assert.ok(bomb.length < 20_000);
  assert.throws(() => readZipEntry(bomb, "resultat.json", MAX_JSON_BYTES), /plus de 100000 octets/);
  // Archive elle-même trop grosse : refusée avant toute lecture.
  const r = resultOfArtifact(Buffer.alloc(MAX_ZIP_BYTES + 1), FIGHT);
  assert.match(r.error, /archive de plus de/);
});

test("artefact : du zip au résultat validé ; JSON invalide et erreur du rejeu rendus en erreur", () => {
  const ok = resultOfArtifact(zipOf([{ name: "resultat.json", data: json, descriptor: true }]), FIGHT);
  assert.ok(ok.result);
  assert.match(resultOfArtifact(zipOf([{ name: "resultat.json", data: "{pas du json" }]), FIGHT).error, /JSON invalide/);
  assert.match(resultOfArtifact(zipOf([{ name: "autre.json", data: "{}" }]), FIGHT).error, /Artefact du rejeu refusé/);
  const failed = JSON.stringify({ format: "rejeu-tour/1", erreur: "rapport du combat 1 : réponse 404 de leekwars.com" });
  assert.strictEqual(resultOfArtifact(zipOf([{ name: "resultat.json", data: failed }]), FIGHT).error,
    "Le rejeu a échoué : rapport du combat 1 : réponse 404 de leekwars.com");
});

test("résultat réel : validé, champs lus seulement, tours et divergences conservés", () => {
  const { result } = checkTurnReplay(fixture, FIGHT);
  assert.deepStrictEqual(result.version, { ref: "HEAD", commit: "01b9066" });
  assert.strictEqual(result.poireaux.length, 1);
  const [p] = result.poireaux;
  assert.deepStrictEqual([p.id, p.nom, p.ia], [136559, "Poireautecteur", "Poireautecteur_Book"]);
  assert.strictEqual(p.tours.length, 48);
  assert.deepStrictEqual(p.tours.filter((t) => t.identique === false).map((t) => t.tour), [3, 6, 8, 37, 45]);
  const t3 = p.tours.find((t) => t.tour === 3);
  assert.deepStrictEqual(t3.joue, { actions: ["déplacement 81>44 (4 PM)", "puce helmet>Poireautecteur#1@44 (3 PT)", "parole (1 PT)", "parole (1 PT)"], pt: 5, pm: 4 });
  assert.deepStrictEqual([t3.rejoue.pt, t3.rejoue.pm, t3.rejoue.score], [2, 4, 38.5]);
  assert.deepStrictEqual(t3.enQuoi, ["objet", "pt"]);
  assert.match(t3.resume, /^action 2 : joué « puce helmet/);
  assert.strictEqual(t3.etat.fidele, true);
  assert.strictEqual(p.tours.find((t) => t.tour === 6).etat.memoireFidele, false);
  // Alternatives, coup écarté et plan du faisceau ne sont pas gardés.
  assert.strictEqual(t3.rejoue.alternatives, undefined);
  assert.strictEqual(result.limites.length, 8);
  assert.strictEqual(result.tronque, null);
  assert.ok(Buffer.byteLength(JSON.stringify(result)) < Buffer.byteLength(json));
});

test("résultat : format, combat et structure vérifiés ; textes coupés et nettoyés ; listes bornées", () => {
  assert.match(checkTurnReplay(null, FIGHT).error, /objet JSON attendu/);
  assert.match(checkTurnReplay({ ...fixture, format: "rejeu-tour/2" }, FIGHT).error, /Format du résultat inattendu/);
  assert.match(checkTurnReplay(fixture, 1).error, /autre combat/);
  assert.match(checkTurnReplay({ ...fixture, poireaux: "x" }, FIGHT).error, /poireaux/);
  const bad = structuredClone(fixture);
  bad.poireaux[0].tours[2].tour = "3; rm -rf";
  assert.match(checkTurnReplay(bad, FIGHT).error, /tour illisible/);
  const noisy = structuredClone(fixture);
  const turn = noisy.poireaux[0].tours[2];
  turn.divergence.resume = `ligne\u0000un\nligne deux ${"y".repeat(5000)}`;
  turn.joue.actions = Array.from({ length: 500 }, (_, i) => `action ${i}`);
  turn.joue.pt = "5";
  turn.divergence.enQuoi = ["pt", "<script>"];
  noisy.limites = Array.from({ length: 100 }, () => "z".repeat(5000));
  noisy.secret = "champ inconnu";
  const { result } = checkTurnReplay(noisy, FIGHT);
  const t = result.poireaux[0].tours[2];
  assert.ok(t.resume.startsWith("ligne un ligne deux yy") && t.resume.length === 600 && t.resume.endsWith("…"));
  assert.strictEqual(t.joue.actions.length, 40);
  assert.strictEqual(t.joue.pt, null);
  assert.deepStrictEqual(t.enQuoi, ["pt"]);
  assert.strictEqual(result.limites.length, 12);
  assert.ok(result.limites.every((l) => l.length === 600));
  assert.strictEqual(result.secret, undefined);
});

test("résultat tronqué par le workflow : tours identiques sans état ni détail, tours omis listés", () => {
  const cut = structuredClone(fixture);
  const same = cut.poireaux[0].tours.find((t) => t.divergence.identique);
  same.rejoue = { identiqueAuJoue: true, score: 12 };
  delete same.etat;
  cut.tronque = { reductions: ["détail retiré des tours identiques", "tours retirés"], toursOmis: ["Poireautecteur:48"] };
  const { result } = checkTurnReplay(cut, FIGHT);
  const t = result.poireaux[0].tours.find((x) => x.tour === same.tour);
  assert.strictEqual(t.etat, null);
  assert.deepStrictEqual(t.rejoue, { actions: [], pt: null, pm: null, choix: null, score: 12, erreur: null });
  assert.strictEqual(t.identique, true);
  assert.deepStrictEqual(result.tronque.toursOmis, ["Poireautecteur:48"]);
});

test("Claude : tours divergents seulement, 20 au plus, textes coupés, état incertain signalé, limites jointes", () => {
  const { result } = checkTurnReplay(fixture, FIGHT);
  const s = replayForClaude(result);
  assert.strictEqual(s.combat, FIGHT);
  assert.strictEqual(s.versionRejouee, "01b9066");
  const [p] = s.poireaux;
  assert.deepStrictEqual([p.toursCompares, p.identiques], [48, 43]);
  assert.deepStrictEqual(p.divergents.map((t) => t.tour), [3, 6, 8, 37, 45]);
  assert.deepStrictEqual(p.divergents[0], {
    tour: 3,
    joue: "déplacement 81>44 (4 PM) ; puce helmet>Poireautecteur#1@44 (3 PT) ; parole (1 PT) ; parole (1 PT)",
    rejoue: "déplacement 81>44 (4 PM) ; parole (1 PT) ; parole (1 PT)",
    ecart: "action 2 : joué « puce helmet>Poireautecteur#1@44 (3 PT) », rejoué « (fin du tour) » ; PT 5/10 joués, 2/10 rejoués",
    pt: "5 joués, 2 rejoués",
    pm: "4 joués, 4 rejoués",
  });
  assert.strictEqual(p.divergents[1].etatIncertain, true);
  assert.strictEqual(s.limites.length, 8);
  assert.ok(s.limites.every((l) => l.length <= 400));
  // Taille mesurée sur la sortie réelle : quelques Ko, loin des 46 Ko du résultat.
  assert.ok(JSON.stringify(s).length < 6000, `${JSON.stringify(s).length} caractères`);
  // Combat à 60 tours divergents sur deux poireaux : 20 au plus pour tout le combat.
  const many = structuredClone(result);
  many.poireaux = [0, 1].map((k) => ({ ...many.poireaux[0], nom: `P${k}`,
    tours: Array.from({ length: 30 }, (_, i) => ({ ...many.poireaux[0].tours[2], tour: i + 1, resume: "r".repeat(1000) })) }));
  const big = replayForClaude(many);
  assert.deepStrictEqual(big.poireaux.map((x) => x.divergents.length), [20, 0]);
  assert.deepStrictEqual(big.poireaux.map((x) => x.divergentsOmis), [10, 30]);
  assert.ok(big.poireaux[0].divergents.every((t) => t.ecart.length <= 200));
  assert.strictEqual(CLAUDE_TURNS, 20);
});

test("revue : sans rejeu, données identiques ; rejeux retirés du dernier au premier au-delà de la borne", () => {
  const base = { poireau: { nom: "K" }, combats: [1, 2] };
  assert.deepStrictEqual(reviewInput(base, [], 1000), { input: JSON.stringify(base), rejeux: 0 });
  const r = { combat: 1, poireaux: [], limites: ["l".repeat(100)] };
  const all = reviewInput(base, [r, r, r], 10_000);
  assert.strictEqual(all.rejeux, 3);
  assert.deepStrictEqual(JSON.parse(all.input).rejeux.length, 3);
  const one = reviewInput(base, [r, r, r], JSON.stringify({ ...base, rejeux: [r] }).length);
  assert.strictEqual(one.rejeux, 1);
  assert.deepStrictEqual(reviewInput(base, [r], 10), { input: JSON.stringify(base), rejeux: 0 });
});

test("suivi : run retrouvé par son titre, sa branche, son chemin et sa date ; tours et poireaux de la demande validés", () => {
  const since = Date.parse("2026-12-10T10:00:00Z");
  const run = (id, title, extra = {}) => ({
    id, display_title: title, status: "queued", head_branch: "main", path: ".github/workflows/rejeu-tour.yml",
    created_at: "2026-12-10T10:00:05Z", ...extra,
  });
  const runs = [
    run(1, "Rejeu abcd1 · combat 9"),
    run(2, "Rejeu abcd · combat 9"),
    run(3, "Déploiement"),
  ];
  assert.strictEqual(findRun(runs, "abcd", "main", since).id, 2);
  assert.strictEqual(findRun(runs, "zz", "main", since), null);
  assert.strictEqual(findRun(undefined, "abcd", "main", since), null);
  // Autre branche, autre workflow, run antérieur à la demande (au-delà de la marge d'horloge) : refusés.
  assert.strictEqual(findRun([run(4, "Rejeu abcd · combat 9", { head_branch: "piege" })], "abcd", "main", since), null);
  assert.strictEqual(findRun([run(5, "Rejeu abcd · combat 9", { path: ".github/workflows/autre.yml" })], "abcd", "main", since), null);
  assert.strictEqual(findRun([run(6, "Rejeu abcd · combat 9", { path: undefined })], "abcd", "main", since), null);
  assert.strictEqual(findRun([run(7, "Rejeu abcd · combat 9", { created_at: "2026-12-10T09:58:59Z" })], "abcd", "main", since), null);
  assert.strictEqual(findRun([run(8, "Rejeu abcd · combat 9", { created_at: undefined })], "abcd", "main", since), null);
  // Dans la marge d'horloge, chemin suffixé par la référence : acceptés.
  assert.strictEqual(findRun([run(9, "Rejeu abcd · combat 9", { created_at: "2026-12-10T09:59:30Z", path: ".github/workflows/rejeu-tour.yml@main" })], "abcd", "main", since).id, 9);
  // Deux runs au même titre : le plus ancien, quel que soit l'ordre de la liste.
  const twins = [run(11, "Rejeu abcd · combat 9", { created_at: "2026-12-10T10:01:00Z" }), run(12, "Rejeu abcd · combat 9", { created_at: "2026-12-10T10:00:10Z" })];
  assert.strictEqual(findRun(twins, "abcd", "main", since).id, 12);
  assert.strictEqual(turnsParam(undefined), "");
  assert.strictEqual(turnsParam([7, 3, 7]), "3,7");
  assert.throws(() => turnsParam("3,7"));
  assert.throws(() => turnsParam([0]));
  assert.throws(() => turnsParam([1.5]));
  assert.throws(() => turnsParam(Array.from({ length: 101 }, (_, i) => i + 1)));
  assert.deepStrictEqual(leekCandidates({ leekId: 5, us: [{ id: 5 }, { id: 8 }, { id: -1 }, {}] }), [5, 8]);
  assert.deepStrictEqual(leekCandidates({}), []);
});

test("déclenchement : refus certains distingués (workflow absent, entrées différentes, jeton) ; autres erreurs comptées", () => {
  const gh = (status, msg) => new HttpsError(status === 404 || status === 403 ? "permission-denied" : "unavailable", `GitHub refuse (${status}) : ${msg}`);
  assert.strictEqual(dispatchRefusal(gh(404, "Not Found")), "no-workflow");
  assert.strictEqual(dispatchRefusal(gh(422, "Workflow does not have 'workflow_dispatch' trigger")), "no-workflow");
  assert.strictEqual(dispatchRefusal(gh(422, 'Unexpected inputs provided: ["ref"]')), "workflow-inputs");
  assert.strictEqual(dispatchRefusal(gh(422, "Required input 'fight' not provided")), "workflow-inputs");
  assert.strictEqual(dispatchRefusal(gh(422, "No ref found for: main")), "other");
  assert.strictEqual(dispatchRefusal(gh(403, "Resource not accessible by personal access token")), "denied");
  assert.strictEqual(dispatchRefusal(new HttpsError("permission-denied", "Jeton GitHub refusé ou expiré : remplace-le (menu ⋮ › Mon dépôt d'IA).")), "denied");
  assert.strictEqual(dispatchRefusal(gh(500, "Server Error")), null);
  assert.strictEqual(dispatchRefusal(new HttpsError("unavailable", "GitHub ne répond pas : réessaie plus tard.")), null);
  assert.strictEqual(dispatchRefusal(new Error("(404)")), null);
});

test("rangement : résultat refusé au-delà de 200 000 caractères", () => {
  const result = (n) => ({ format: "rejeu-tour/1", combat: { id: 1, date: null }, version: { ref: null, commit: null }, poireaux: [], limites: ["x".repeat(n)], tronque: null });
  const small = storedResult(result(10));
  assert.deepStrictEqual(JSON.parse(small.text), result(10));
  const big = storedResult(result(MAX_STORED_CHARS));
  assert.match(big.error, /trop volumineux/);
  assert.strictEqual(big.text, undefined);
});
