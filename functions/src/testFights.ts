import { onCall, HttpsError } from "firebase-functions/v2/https";
import { deployingMessage } from "./deployLock";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { getFirestore, FieldValue, DocumentReference } from "firebase-admin/firestore";
import { lwGet } from "./leekwars";
import { lwAuth, LwError, NoCredentials } from "./session";
import { ACCOUNTS_KEY } from "./crypto";
import { requireMember } from "./access";
import { Kind, summarizeFight, targetOf, toHttps } from "./fights";
import { loadCostOf, reportTexts, safeIndicators } from "./analysis";
import { cutCounts } from "./cuts";
import { fightReport, FightReport, RawFightLogs } from "./fightReport";
import { fightVersion } from "./archive";
import { saveTestRaw } from "./rawStore";
import type { CostOf, FightIndicators } from "./indicators";

/**
 * Combats de test (gratuits, hors classement) contre les robots de Leek Wars. `startTestSeries` vérifie la cible et range
 * la demande dans `testSeries/{id}` ; `playTestSeries`, déclenché par sa création, règle le scénario de test HQ du compte
 * (un par type, réutilisé), joue les combats l'un après l'autre et range chacun dans `testFights/{id}`. Le détail et le
 * journal de chaque combat sont aussi rangés dans `fightRaw`, marqués `test: true` (`saveTestRaw`), pour l'export ; `fights`,
 * stats et versions ne reçoivent aucun combat de test. Fonctions pures testées par `test/testFights.test.js`.
 */

/** Robots de Leek Wars (id de poireau négatif) ; leur niveau est adapté par le jeu. */
export const BOTS: Record<number, string> = { [-1]: "Domingo", [-2]: "Betalpha", [-3]: "Tisma", [-4]: "Guj", [-5]: "Hachess", [-6]: "Rex" };
const BOT_IDS = Object.keys(BOTS).map(Number).sort((a, b) => b - a);
/** Poireaux par camp selon le type de combat. */
const MAX_PER_SIDE: Record<Kind, number> = { solo: 1, farmer: 4, team: 6 };
const SCENARIO_TYPE: Record<Kind, number> = { solo: 0, farmer: 1, team: 2 };
const MAX_COUNT = 20;
/** Une série du même fermier plus récente que ce délai bloque une nouvelle série. */
const BUSY_MS = 15 * 60 * 1000;
/** Arrêt propre avant la limite de 540 s du déclencheur. */
const DEADLINE_MS = 390 * 1000;
/** Séries de test par membre et par jour. */
const MAX_SERIES_PER_DAY = 30;
const POLL_MS = 2000;
const FIGHT_WAIT_MS = 90 * 1000;
const FINISHED = 2;

/**
 * IA de bot du site, par niveau croissant. Chemins repris tels quels du client officiel (`botAIs` de `filesystem.ts`) :
 * « confirmed » y est sans barre initiale.
 */
export const BOT_AIS = { lambda: "/lambda", normal: "/normal", confirmed: "confirmed", expert: "/expert" } as const;
export type BotAi = keyof typeof BOT_AIS;
export const botAiOf = (v: unknown): BotAi => (typeof v === "string" && Object.hasOwn(BOT_AIS, v) ? (v as BotAi) : "lambda");

/** IA de test du dépôt d'IA (`src/Tests/<nom>.ts`), par son chemin sur le site. */
export const TEST_AI_RE = /^Tests\/[A-Za-z0-9_-]{1,60}\.ts$/;

/** `ai` : IA de test jouée par nos poireaux à la place de la leur (null : leur IA). */
/** `botAi` : niveau d'IA du site, ou IA de test du dépôt (`Tests/<nom>.ts`) que jouent les robots. */
/** `opponent` : en solo, un de nos poireaux (même compte) comme adversaire, à la place des robots ; il joue `botAi` si c'est
 * une IA de test, sinon sa propre IA. */
export type TestOptions = {
  bot: number | null; botAi: BotAi | string; seed: number | null; ai: string | null; opponent: number | null;
  /** Nom de l'adversaire, pour l'affichage (posé à la création de la série). */
  opponentName?: string;
};

/** IA des robots, validée : une IA de test du dépôt telle quelle, sinon un niveau du site (Lambda par défaut). */
export const robotAiOf = (v: unknown): BotAi | string => (typeof v === "string" && TEST_AI_RE.test(v) ? v : botAiOf(v));

/** Chemin passé à Leek Wars pour l'IA des robots. */
export const robotAiPath = (v: unknown): string => {
  const a = robotAiOf(v);
  return TEST_AI_RE.test(a) ? a : BOT_AIS[a as BotAi];
};

/**
 * Options d'une série, validées : robot fixe en solo seulement, graine entière de 1 à 2147483647 ou null, IA de test de
 * la forme `Tests/<nom>.ts` ou null.
 */
export function testOptions(kind: Kind, data: any): TestOptions {
  const bot = data?.bot == null ? null : Number(data.bot);
  if (bot != null && (kind !== "solo" || !BOTS[bot])) throw new HttpsError("invalid-argument", "Robot inconnu.");
  const seed = data?.seed == null ? null : Number(data.seed);
  if (seed != null && (!Number.isInteger(seed) || seed < 1 || seed > 2147483647)) {
    throw new HttpsError("invalid-argument", "Graine invalide : un entier de 1 à 2147483647.");
  }
  const ai = data?.ai == null ? null : String(data.ai);
  if (ai != null && !TEST_AI_RE.test(ai)) throw new HttpsError("invalid-argument", "IA de test inconnue.");
  const opponent = data?.opponent == null ? null : Number(data.opponent);
  if (opponent != null && (kind !== "solo" || bot != null || !Number.isInteger(opponent) || opponent <= 0)) {
    throw new HttpsError("invalid-argument", "Adversaire inconnu.");
  }
  // Adversaire de nos poireaux : sa propre IA, ou une IA de test (les niveaux du site ne valent que pour les robots).
  const botAi = opponent != null && !TEST_AI_RE.test(String(data?.botAi ?? "")) ? "lambda" : robotAiOf(data?.botAi);
  return { bot, botAi, seed, ai, opponent };
}

/**
 * Robots du combat `index` (à partir de 0) : en solo, le robot choisi, ou les six à tour de rôle ; en fermier et en
 * équipe, autant de robots distincts que de nos poireaux (6 au plus), tirés au hasard.
 */
export function botsFor(kind: Kind, ours: number, bot: number | null, index: number, rand: () => number = Math.random): number[] {
  if (kind === "solo") return [bot ?? BOT_IDS[index % BOT_IDS.length]];
  const pool = [...BOT_IDS];
  const picked: number[] = [];
  const n = Math.min(Math.max(1, ours), pool.length);
  while (picked.length < n) picked.push(pool.splice(Math.floor(rand() * pool.length), 1)[0]);
  return picked;
}

/**
 * Opérations par tour d'un combat : pour chacun de nos poireaux, `data.ops` (total du combat par entité) divisé par ses
 * tours joués, comme le front officiel ; le plus élevé, ou null si le combat ne les donne pas.
 */
export function opsPerTurnOf(f: any, names: string[], indicators: FightIndicators | null): number | null {
  const ops = f?.data?.ops;
  if (!ops || typeof ops !== "object") return null;
  let max: number | null = null;
  for (const l of Array.isArray(f.data.leeks) ? f.data.leeks : []) {
    if (l.summon || !names.includes(l.name) || typeof ops[l.id] !== "number") continue;
    const turns = indicators?.leeks.find((x) => x.name === l.name)?.turns ?? f.report?.duration ?? 1;
    const v = Math.round(ops[l.id] / Math.max(1, turns));
    if (max == null || v > max) max = v;
  }
  return max;
}

export type Outcome = { result: "win" | "draw" | "loss"; searchCuts: number; gameCuts: number; error: boolean; opsPerTurn: number | null };

/**
 * Bilan d'un combat de test. Nos poireaux sont dans le camp 1 (équipe 0 du scénario) : le vainqueur 1 est une victoire,
 * 2 une défaite, 0 un nul. Recherches écourtées (l'IA tient son budget, normal) et coupures du jeu (tour perdu, module
 * rechargé) comptées à part (`cutCounts`, règle dans `cuts.ts`). Erreur : erreur du jeu sur le code de l'IA.
 */
export function outcomeOf(winner: unknown, report: FightReport | null, opsPerTurn: number | null): Outcome {
  const result = winner === 1 ? "win" : winner === 2 ? "loss" : "draw";
  const c = cutCounts(report);
  return {
    result, opsPerTurn,
    searchCuts: c?.ecourtees ?? 0,
    gameCuts: c?.jeu ?? 0,
    error: !!report && report.errors.length > 0,
  };
}

/** Bilan d'une série. `searchCuts` / `gameCuts` : totaux sur ses combats. Une série d'avant la distinction n'a que `cuts`
 * (combats avec une coupure, sans distinction) : l'app l'affiche comme « non distingué ». */
export type Tally = {
  played: number; wins: number; draws: number; losses: number; searchCuts: number; gameCuts: number; errors: number; opsMaxTurn: number | null;
};

/** Bilan de la série après un combat de plus. */
export function addOutcome(t: Tally, o: Outcome): Tally {
  return {
    played: t.played + 1,
    wins: t.wins + (o.result === "win" ? 1 : 0),
    draws: t.draws + (o.result === "draw" ? 1 : 0),
    losses: t.losses + (o.result === "loss" ? 1 : 0),
    searchCuts: t.searchCuts + o.searchCuts,
    gameCuts: t.gameCuts + o.gameCuts,
    errors: t.errors + (o.error ? 1 : 0),
    opsMaxTurn: o.opsPerTurn == null ? t.opsMaxTurn : Math.max(t.opsMaxTurn ?? 0, o.opsPerTurn),
  };
}

/** Scénarios de `test-scenario/get-all`, rendus en objet ou en liste. */
export function scenarioList(payload: any): any[] {
  const s = payload?.scenarios ?? payload;
  if (Array.isArray(s)) return s;
  return s && typeof s === "object" ? Object.values(s) : [];
}

/** Chemin de l'IA d'un poireau dans une réponse de Leek Wars (`ai` objet ou chaîne). */
const aiPath = (ai: any): string | null =>
  typeof ai === "string" ? ai : (ai?.path ?? ai?.file_path ?? ai?.name ?? null);

/**
 * Lance une série de 1 à 20 combats de test (solo, fermier ou équipe) contre des robots. Propriété vérifiée comme pour
 * les combats classés ; refusée si une série du même compte est en attente ou en cours depuis moins de 15 min.
 */
export const startTestSeries = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  let t: Awaited<ReturnType<typeof targetOf>>;
  try {
    t = await targetOf(uid, req.data);
  } catch (e) {
    throw toHttps(e);
  }
  const busy = await deployingMessage(t.farmerId);
  if (busy) throw new HttpsError("failed-precondition", busy);
  const options = testOptions(t.kind, req.data);
  if (options.opponent != null) {
    // Adversaire : un autre poireau de l'appelant, du même compte que le poireau testé.
    const o = (await getFirestore().doc(`leeks/${options.opponent}`).get()).data();
    if (!o || o.ownerUid !== uid || Number(o.farmerId) !== t.farmerId || Number(o.id) === Number(t.leek?.id)) {
      throw new HttpsError("invalid-argument", "L'adversaire doit être un autre poireau du même compte.");
    }
    options.opponentName = String(o.name ?? options.opponent);
  }
  const count = Math.min(MAX_COUNT, Math.max(1, Math.floor(Number(req.data?.count)) || 1));
  const db = getFirestore();
  const ref = db.collection("testSeries").doc();
  // Verrou par compte et quota par membre, pris dans une transaction : deux appels simultanés ne lancent pas deux séries.
  const lock = db.doc(`usage/testLock-${t.farmerId}`);
  const quota = db.doc(`usage/tests-${uid}-${new Date().toISOString().slice(0, 10)}`);
  await db.runTransaction(async (tx) => {
    const [l, q] = await Promise.all([tx.get(lock), tx.get(quota)]);
    if (Number(l.get("until") ?? 0) > Date.now()) {
      throw new HttpsError("failed-precondition", "Une série de test est déjà en cours sur ce compte : attends sa fin.");
    }
    const used = Number(q.get("count") ?? 0);
    if (used >= MAX_SERIES_PER_DAY) throw new HttpsError("resource-exhausted", `Limite de ${MAX_SERIES_PER_DAY} séries de test par jour atteinte.`);
    tx.set(lock, { until: Date.now() + BUSY_MS, seriesId: ref.id, uid });
    tx.set(quota, { count: used + 1, uid });
    tx.set(ref, {
      ownerUid: uid, farmerId: t.farmerId, kind: t.kind, label: t.label, leekId: t.leek?.id ?? null, compositionId: t.compositionId,
      options, count, played: 0, wins: 0, draws: 0, losses: 0, searchCuts: 0, gameCuts: 0, errors: 0, opsMaxTurn: null, aiVersion: null,
      status: "queued", createdAt: FieldValue.serverTimestamp(),
    });
  });
  return { id: ref.id };
});

type Ours = { id: number; name: string; ai: string };

/** Nos poireaux de la série, avec le chemin de leur IA : le poireau, ceux du compte (4 au plus) ou ceux de la composition. */
async function oursOf(s: any): Promise<Ours[]> {
  const db = getFirestore();
  const withAi = async (leeks: { id: number; name: string }[]) => {
    const out: Ours[] = [];
    for (const l of leeks) {
      const r = await lwGet<any>(`leek/get/${l.id}`);
      const ai = aiPath(r?.ai ?? r?.leek?.ai);
      if (!ai) throw new HttpsError("failed-precondition", `Aucune IA sur ${l.name} : déploie une IA avant de tester.`);
      out.push({ ...l, ai });
    }
    return out;
  };
  if (s.kind === "solo") {
    const l = (await db.doc(`leeks/${s.leekId}`).get()).data();
    if (!l || l.ownerUid !== s.ownerUid) throw new HttpsError("not-found", "Poireau inconnu : lance une synchro.");
    return withAi([{ id: Number(l.id), name: String(l.name) }]);
  }
  if (s.kind === "farmer") {
    const snap = await db.collection("leeks").where("ownerUid", "==", s.ownerUid).where("farmerId", "==", s.farmerId).get();
    const leeks = snap.docs.map((d) => d.data()).sort((a, b) => (b.level ?? 0) - (a.level ?? 0)).slice(0, MAX_PER_SIDE.farmer);
    if (!leeks.length) throw new HttpsError("failed-precondition", "Aucun poireau sur ce compte : lance une synchro.");
    return withAi(leeks.map((l) => ({ id: Number(l.id), name: String(l.name) })));
  }
  const res = await lwAuth<any>(s.farmerId, "GET", "team-composition/get-farmer-compositions");
  const list = res?.compositions ?? res;
  const comps: any[] = Array.isArray(list) ? list : list && typeof list === "object" ? Object.values(list) : [];
  const comp = comps.find((c) => Number(c?.id) === Number(s.compositionId));
  if (!comp) throw new HttpsError("not-found", "Composition inconnue pour ce compte.");
  const leeks: Ours[] = [];
  for (const l of (comp.leeks ?? []).slice(0, MAX_PER_SIDE.team)) {
    const ai = aiPath(l.ai);
    if (!ai) throw new HttpsError("failed-precondition", `Aucune IA sur ${l.name ?? l.id} : déploie une IA avant de tester.`);
    leeks.push({ id: Number(l.id), name: String(l.name ?? l.id), ai });
  }
  if (!leeks.length) throw new HttpsError("failed-precondition", "Composition sans poireau.");
  return leeks;
}

/** Scénario de test HQ du compte pour ce type (réutilisé, recréé s'il a disparu), réglé et vidé de ses deux camps. */
async function prepareScenario(s: any, ours: Ours[]): Promise<number> {
  const db = getFirestore();
  const f = Number(s.farmerId);
  const kind = s.kind as Kind;
  const account = db.doc(`accounts/${f}`);
  const known = Number((await account.get()).get(`testScenarios.${kind}`));
  const all = scenarioList(await lwAuth<any>(f, "GET", "test-scenario/get-all"));
  let scenario = all.find((x) => Number(x?.id) === known);
  let id = scenario ? known : NaN;
  if (!scenario) {
    const r = await lwAuth<any>(f, "POST", "test-scenario/new", { name: `Kass'leek HQ · ${kind}` });
    id = Number(r?.id);
    if (!Number.isInteger(id)) throw new HttpsError("internal", "Réponse inattendue de Leek Wars à la création du scénario.");
    await account.set({ testScenarios: { [kind]: id } }, { merge: true });
  }
  const data = { type: SCENARIO_TYPE[kind], ai: ours[0].ai, seed: s.options?.seed ?? null, max_turns: 0 };
  await lwAuth(f, "POST", "test-scenario/update", { id, data: JSON.stringify(data) });
  for (const l of [...(scenario?.team1 ?? []), ...(scenario?.team2 ?? [])]) {
    await lwAuth(f, "DELETE", "test-scenario/delete-leek", { scenario_id: id, leek: l.id });
  }
  for (const l of ours) await lwAuth(f, "POST", "test-scenario/add-leek", { scenario_id: id, leek: l.id, team: 0, ai: l.ai });
  return id;
}

/** Combat terminé (`status` 2), relu toutes les 2 s, 90 s au plus. Détail public, sinon avec la session du compte. */
async function finishedFight(farmerId: number, id: number): Promise<any> {
  const until = Date.now() + FIGHT_WAIT_MS;
  let auth = false;
  for (;;) {
    let f: any;
    if (auth) {
      f = await lwAuth<any>(farmerId, "GET", `fight/get/${id}`, undefined, { relogin: false });
    } else {
      try {
        f = await lwGet<any>(`fight/get/${id}`);
      } catch (e: any) {
        console.error(`Combat de test ${id} : détail public refusé, essai avec la session du compte`, e?.message ?? e);
        auth = true;
        continue;
      }
    }
    if (f?.status === FINISHED) return f;
    if (Date.now() > until) throw new HttpsError("deadline-exceeded", `Combat ${id} toujours en cours après 90 s.`);
    await new Promise((r) => setTimeout(r, POLL_MS));
  }
}

/** Joue la série : un combat à la fois, rangé dès qu'il est terminé, bilan de la série mis à jour après chacun. */
async function playSeries(ref: DocumentReference, s: any) {
  const db = getFirestore();
  const started = Date.now();
  const f = Number(s.farmerId);
  const kind = s.kind as Kind;
  const accounts = await db.collection("accounts").where("ownerUid", "==", s.ownerUid).get();
  const ourFarmers = new Set(accounts.docs.map((d) => Number(d.get("farmerId") ?? d.id)));
  let tally: Tally = { played: 0, wins: 0, draws: 0, losses: 0, searchCuts: 0, gameCuts: 0, errors: 0, opsMaxTurn: null };
  let aiVersion: any = null;
  try {
    await ref.update({ status: "running", startedAt: FieldValue.serverTimestamp() });
    // IA de test choisie : nos poireaux la jouent à la place de leur IA, le temps de la série.
    const ai = s.options?.ai;
    const ours = (await oursOf(s)).map((l) => (typeof ai === "string" && TEST_AI_RE.test(ai) ? { ...l, ai } : l));
    const scenario = await prepareScenario(s, ours);
    // Adversaire choisi parmi nos poireaux : ajouté une fois au camp d'en face, avec sa propre IA ou une IA de test.
    let opponent: Ours | null = null;
    if (Number.isInteger(s.options?.opponent)) {
      const own = (await getFirestore().doc(`leeks/${s.options.opponent}`).get()).data();
      if (!own || own.ownerUid !== s.ownerUid || Number(own.farmerId) !== f) throw new HttpsError("not-found", "Adversaire inconnu.");
      const r = await lwGet<any>(`leek/get/${own.id}`);
      const testAi = typeof s.options?.botAi === "string" && TEST_AI_RE.test(s.options.botAi) ? s.options.botAi : null;
      const ai = testAi ?? aiPath(r?.ai ?? r?.leek?.ai);
      if (!ai) throw new HttpsError("failed-precondition", `Aucune IA sur ${own.name} : déploie une IA ou choisis une IA de test.`);
      opponent = { id: Number(own.id), name: String(own.name), ai };
      await lwAuth(f, "POST", "test-scenario/add-leek", { scenario_id: scenario, leek: opponent.id, team: 1, ai: opponent.ai });
    }
    const botAi = robotAiPath(s.options?.botAi);
    let costOf: CostOf | null = null;
    let texts: [Record<string, string>, Record<string, string>] | null = null;
    let bots: number[] = [];
    for (let i = 0; i < Number(s.count); i++) {
      if (Date.now() - started > DEADLINE_MS) {
        await ref.update({ status: "stopped", stoppedBy: "Temps écoulé", endedAt: FieldValue.serverTimestamp() });
        return;
      }
      // Déploiement par HQ commencé sur ce compte pendant la série : arrêt avant le combat suivant.
      const busy = await deployingMessage(f);
      if (busy) {
        await ref.update({ ...tally, aiVersion, status: "stopped", stoppedBy: busy, endedAt: FieldValue.serverTimestamp() });
        return;
      }
      const next = opponent ? [] : botsFor(kind, ours.length, s.options?.bot ?? null, i);
      if (next.join() !== bots.join()) {
        for (const b of bots) await lwAuth(f, "DELETE", "test-scenario/delete-leek", { scenario_id: scenario, leek: b });
        for (const b of next) await lwAuth(f, "POST", "test-scenario/add-leek", { scenario_id: scenario, leek: b, team: 1, ai: botAi });
        bots = next;
      }
      const res = await lwAuth<any>(f, "POST", "ai/test-scenario", { scenario_id: scenario, ai_id: ours[0].ai });
      const fightId = Number(res?.fight ?? res?.fight_id ?? res?.id);
      if (!Number.isInteger(fightId)) throw new HttpsError("internal", "Réponse inattendue de Leek Wars au lancement du test.");
      const fight = await finishedFight(f, fightId);
      let logs: RawFightLogs | null = null;
      try {
        logs = await lwAuth<RawFightLogs>(f, "GET", `fight/get-logs/${fightId}`, undefined, { relogin: false });
      } catch (e: any) {
        console.error(`Combat de test ${fightId} : journal de l'IA illisible`, e?.message ?? e);
      }
      const summary = summarizeFight(fight, ourFarmers);
      // Contre un de nos poireaux, les deux camps sont à nous : « nous » = le camp testé seulement.
      const names = opponent ? ours.map((l) => l.name) : summary.usNames.length ? summary.usNames : ours.map((l) => l.name);
      costOf ??= await loadCostOf();
      const indicators = safeIndicators(fight, names, costOf);
      if (logs) texts ??= await reportTexts();
      const report = logs ? fightReport(fight, logs, names, ...texts!) : null;
      // Journal et indicateurs de l'adversaire quand c'est un de nos poireaux (Leek Wars rend les journaux des deux camps).
      const opponentReport = opponent && logs ? fightReport(fight, logs, [opponent.name], ...texts!) : null;
      const opponentIndicators = opponent ? safeIndicators(fight, [opponent.name], costOf) : null;
      const version = fightVersion(logs, [], "", 0);
      const outcome = outcomeOf(fight.winner, report, opsPerTurnOf(fight, names, indicators));
      const raw = await saveTestRaw(fight, logs, { ownerUid: s.ownerUid, farmerId: f, seriesId: ref.id, aiVersion: version }, "test-hq");
      await db.doc(`testFights/${fightId}`).set({
        ...(raw ? { raw } : {}),
        ...summary, usNames: names, result: outcome.result, indicators, opsPerTurn: outcome.opsPerTurn,
        ...(report ? { fightReport: report } : { fightReportError: "Journal de l'IA illisible au moment du combat." }),
        ...(opponent ? { opponent: { id: opponent.id, name: opponent.name, ai: opponent.ai }, opponentIndicators } : {}),
        ...(opponentReport ? { opponentReport } : {}),
        ownerUid: s.ownerUid, farmerId: f, seriesId: ref.id, index: i + 1, bots, test: true, status: "done", aiVersion: version,
        doneAt: FieldValue.serverTimestamp(),
      });
      tally = addOutcome(tally, outcome);
      aiVersion ??= version;
      await ref.update({ ...tally, aiVersion, status: "running" });
    }
    await ref.update({ status: "done", endedAt: FieldValue.serverTimestamp() });
  } catch (e: any) {
    // Une erreur inattendue n'expose pas son message interne : le détail reste dans le journal du serveur.
    const known = e instanceof HttpsError || e instanceof LwError || e instanceof NoCredentials;
    const stoppedBy = known ? toHttps(e).message : "Erreur inattendue du serveur.";
    console.error(`Série de test ${ref.id} arrêtée au combat ${tally.played + 1}`, stoppedBy, e);
    await ref.update({ ...tally, aiVersion, status: "error", stoppedBy, endedAt: FieldValue.serverTimestamp() });
  }
}

/** Joue une série dès sa création. Pas de nouvel essai : une série en erreur garde ses combats joués et dit pourquoi. */
export const playTestSeries = onDocumentCreated(
  { document: "testSeries/{id}", secrets: [ACCOUNTS_KEY], timeoutSeconds: 540, memory: "512MiB", retry: false },
  async (event) => {
    const snap = event.data;
    if (!snap) return;
    try {
      await playSeries(snap.ref, snap.data());
    } catch (e) {
      console.error(`Série de test ${snap.id} : bilan non écrit`, e);
    } finally {
      // Libère le compte pour une nouvelle série, sauf si le verrou appartient déjà à une autre série.
      const lock = getFirestore().doc(`usage/testLock-${snap.get("farmerId")}`);
      await getFirestore().runTransaction(async (tx) => {
        const l = await tx.get(lock);
        if (l.get("seriesId") === snap.id) tx.update(lock, { until: 0 });
      }).catch((e) => console.error(`Série de test ${snap.id} : verrou non libéré`, e));
    }
  },
);
