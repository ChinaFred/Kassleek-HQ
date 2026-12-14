/**
 * Déploiement des IA par HQ (ADR-003), étape 2 : écriture réelle, en mode `hq`.
 * - `setDeployMode` : chemin de déploiement de l'appelant (`users/{uid}.deployMode`, `workflow` par défaut, ou `hq`).
 * - `startDeploy` : vérifie le commit (branche par défaut, checks au vert, ou pas rouges pour une version déjà publiée), numérote la
 *   version (`deployCounters/{uid}`, fusionné à chaque fois avec `publications.json`), crée `deployments/{id}` et met en file une
 *   tâche par compte visé. 10 déploiements par jour (20 lancés par ticket, compteur à part), un seul en cours par éleveur.
 *   Cœur commun avec `ticketDeploy` : `prepareLaunch` (contrôles) et `launchDeploy` (lancement).
 * - `deployAccount` : file Cloud Tasks à une tâche à la fois ; chaque tâche relit le commit sur GitHub par son sha (le code
 *   des IA n'est jamais rangé dans Firestore), puis écrit le compte : dossiers absents, IA absentes, IA qui diffèrent, puis,
 *   si l'éleveur l'a confirmé (`supprimer: true` et la liste vue, `corbeille`), met à la corbeille les IA et dossiers absents
 *   du dépôt (liste recalculée par la tâche, réduite aux chemins confirmés, `deployTrash.ts`), et enfin `DEPLOYED.ts`. Relancer le même commit ne réécrit que ce qui diffère.
 * Fonctions pures dans `deployRelease.ts`.
 */
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { onTaskDispatched } from "firebase-functions/v2/tasks";
import { getFunctions } from "firebase-admin/functions";
import { getFirestore, FieldValue, type DocumentSnapshot } from "firebase-admin/firestore";
import { requireMember } from "./access";
import { ACCOUNTS_KEY } from "./crypto";
import { LEEKWARS_GITHUB_TOKEN, Repo, gh, enc, requireRepo } from "./github";
import { lwAuth, LwError } from "./session";
import { toHttps } from "./fights";
import {
  SHA_RE, RELEASE_FILE, deployTarget, isReleaseFile, normalizeAiPath, ownedFarmerId, planOf, readAccount, readBlobs, readSources,
  trashOfAccount,
} from "./hqDeploy";
import { MAX_TRASH, confirmedOnly, emptyFolders, pathHash, type Trash } from "./deployTrash";
import {
  AccountState, Counter, FINAL_STATES, accountState, actionsOf, buildRelease, deploymentState, folderAndName, hashSources,
  hasStrategySection, mergeCounter, nextNumber, releaseLine,
} from "./deployRelease";
import { MAX_ACCOUNTS, parseVersion } from "./deployVersions";
import { accountLockPath } from "./deployLock";

export type DeployMode = "workflow" | "hq";
const QUEUE = "deployAccount";
/** Verrou de l'éleveur : un déploiement en cours au plus ; expire 20 min après le dernier compte commencé. */
const USER_LOCK_MS = 20 * 60_000;
/** Délai d'une tâche (un compte) ; le travail s'arrête 60 s avant, en le disant. */
const TASK_TIMEOUT_S = 900;
const TASK_BUDGET_MS = (TASK_TIMEOUT_S - 60) * 1000;
/** Plafond journalier des déploiements lancés, par origine : compteur `usage/{kind}-{uid}-{date}` à part pour les tickets. */
export const DAILY_CAPS = { hq: { kind: "hqdeploy", max: 10 }, ticket: { kind: "ticketlaunch", max: 20 } } as const;
export type Origin = keyof typeof DAILY_CAPS;
/** Verrou posé par `ticketDeploy` en attendant que sa tâche lance le déploiement (`reserveTicket`). */
const RESERVATION_MS = 10 * 60_000;
export { MAX_ACCOUNTS };
/** Essais d'une tâche (Cloud Tasks) et attente entre deux. */
const MAX_ATTEMPTS = 2;
const BACKOFF_S = 60;
/** Verrou d'un compte : couvre un essai, l'attente et l'essai suivant ; expire seul si tout s'arrête. */
const ACCOUNT_LOCK_MS = (MAX_ATTEMPTS * TASK_TIMEOUT_S + BACKOFF_S + 120) * 1000;
/** Compteurs du suivi en direct relus dans Firestore toutes les N écritures (au plus 1 écriture par seconde sur le document). */
const PROGRESS_EVERY = 10;
const RATE_LIMIT_RETRIES = 3;
/** Échecs de mise à la corbeille d'un compte au-delà desquels HQ arrête d'essayer (session refusée, panne du site…). */
const MAX_TRASH_ERRORS = 5;

const userLockPath = (uid: string) => `usage/deployLock-${uid}`;
const today = () => new Date().toISOString().slice(0, 10);

/** Mode de déploiement de `uid` : `hq` s'il l'a choisi, sinon `workflow`. */
export async function deployModeOf(uid: string): Promise<DeployMode> {
  return (await getFirestore().doc(`users/${uid}`).get()).get("deployMode") === "hq" ? "hq" : "workflow";
}

/** Change le mode de déploiement de l'appelant. Refusé pendant un déploiement par HQ. */
export const setDeployMode = onCall(async (req) => {
  const uid = await requireMember(req);
  const mode = req.data?.mode;
  if (mode !== "workflow" && mode !== "hq") throw new HttpsError("invalid-argument", "Mode attendu : workflow ou hq.");
  const db = getFirestore();
  await db.runTransaction(async (t) => {
    if (Number((await t.get(db.doc(userLockPath(uid)))).get("until") ?? 0) > Date.now()) {
      throw new HttpsError("failed-precondition", "Un déploiement par HQ est en cours : attends sa fin pour changer de mode.");
    }
    t.set(db.doc(`users/${uid}`), { deployMode: mode, deployModeAt: FieldValue.serverTimestamp() }, { merge: true });
  });
  return { mode };
});

/** Lectures faites avant toute requête GitHub ; remplacées par des doublures dans `test/hqDeployRun.test.js`. */
export type Gate = {
  modeOf: (uid: string) => Promise<DeployMode>;
  usedToday: (uid: string, kind: string) => Promise<number>;
  lockUntil: (uid: string) => Promise<number>;
  repo: (uid: string, admin: boolean) => Promise<Repo>;
};

const gate: Gate = {
  modeOf: deployModeOf,
  usedToday: async (uid, kind) => Number((await getFirestore().doc(`usage/${kind}-${uid}-${today()}`).get()).get("calls") ?? 0),
  lockUntil: async (uid) => Number((await getFirestore().doc(userLockPath(uid)).get()).get("until") ?? 0),
  repo: requireRepo,
};

/**
 * Chemins confirmés par l'éleveur pour la corbeille (`corbeille` de `startDeploy`) : `{ [farmerId]: chemins }`, IA et
 * dossiers vus dans la seconde confirmation. Au plus `maxAccounts` comptes et `MAX_TRASH` chemins par compte, chaque chemin
 * validé par `normalizeAiPath`. Rend l'empreinte de chaque chemin (`pathHash`) par compte ; forme invalide : refus.
 */
export function parseConfirmed(raw: unknown, maxAccounts = MAX_ACCOUNTS): Record<string, string[]> {
  const bad = (why: string) => new HttpsError("invalid-argument", `Liste de la corbeille refusée : ${why}.`);
  if (raw === null || typeof raw !== "object" || Array.isArray(raw)) throw bad("objet attendu (compte -> chemins)");
  const entries = Object.entries(raw as Record<string, unknown>);
  if (entries.length > maxAccounts) throw bad(`${maxAccounts} comptes au plus`);
  const out: Record<string, string[]> = {};
  for (const [id, paths] of entries) {
    if (!/^[1-9]\d{0,11}$/.test(id)) throw bad("identifiant de compte invalide");
    if (!Array.isArray(paths)) throw bad(`liste attendue pour le compte ${id}`);
    if (paths.length > MAX_TRASH) throw bad(`${MAX_TRASH} chemins au plus par compte`);
    const hashes = new Set<string>();
    for (const path of paths) {
      if (typeof path !== "string") throw bad("chemin attendu");
      let normalized: string;
      try {
        normalized = normalizeAiPath(path);
      } catch (e: any) {
        console.error("Déploiement : chemin confirmé refusé", e?.message ?? e);
        throw bad(String(e?.message ?? e));
      }
      hashes.add(pathHash(normalized));
    }
    out[id] = [...hashes];
  }
  return out;
}

/** Raison d'un refus de déploiement (`details.raison` de l'erreur) : `ticketDeploy` en tire son code HTTP. */
export type Raison = "verrou" | "plafond" | "commit" | "controles" | "controles_en_cours";
const refusal = (code: "failed-precondition" | "resource-exhausted", message: string, raison: Raison) => new HttpsError(code, message, { raison });
const LOCKED = "Un déploiement par HQ est déjà en cours : attends sa fin.";
const capMessage = (origin: Origin) => `Plafond de ${DAILY_CAPS[origin].max} déploiements${origin === "ticket" ? " par ticket" : ""} par jour atteint.`;

/**
 * Vrai si le verrou de l'éleveur bloque le déploiement `id` : il court encore et n'est pas la réservation de ce même
 * déploiement (posée par `reserveTicket` avant la mise en file).
 */
export function lockBlocks(lock: { until?: unknown; deploymentId?: unknown }, id: string, now: number): boolean {
  return Number(lock.until ?? 0) > now && lock.deploymentId !== id;
}

/**
 * Refus propre à un ticket : il ne déploie que la tête actuelle de la branche par défaut, et jamais un retour arrière.
 * Message sans « en cours » : le workflow du ticket ne réessaie pas.
 */
export function ticketRefusal(info: { tete: boolean; sha7: string; branche: string }, retour: boolean, versionRemplacee: number | null): string | null {
  if (!info.tete) return `Le commit ${info.sha7} n'est plus la tête de la branche ${info.branche} : un ticket ne déploie que la tête actuelle.`;
  if (retour) {
    return `Retour arrière refusé pour un ticket : la version ${versionRemplacee ?? "?"}, plus récente, est en ligne sur au moins un compte.`;
  }
  return null;
}

/** Demande validée par `startGate` : commit (ou version), corbeille confirmée, dépôt. */
export type Asked = { asked: string | null; version: number | null; supprimer: boolean; confirmes: Record<string, string[]> | null; r: Repo };

/**
 * Contrôles de `startDeploy` avant GitHub : commit bien formé (ou numéro de version), mode `hq`, plafond du jour (celui de
 * `origin`), aucun déploiement en cours. Rend le dépôt seulement si tout passe ; la transaction de `launchDeploy` refait le
 * contrôle du plafond et du verrou.
 */
export async function startGate(uid: string, admin: boolean, data: any, g: Gate = gate, origin: Origin = "hq"): Promise<Asked> {
  const version = parseVersion(data?.version);
  const raw = data?.commit == null || data?.commit === "" ? null : String(data.commit).trim();
  if (version !== null && raw !== null) throw new HttpsError("invalid-argument", "Commit ou version, pas les deux.");
  if (version === null && (raw === null || !SHA_RE.test(raw))) throw new HttpsError("invalid-argument", "Commit attendu : 7 à 40 caractères hexadécimaux.");
  // Corbeille seulement sur demande explicite (booléen vrai) : toute autre valeur vaut « ne rien supprimer ».
  const supprimer = data?.supprimer === true;
  // Seuls les chemins que l'éleveur a vus peuvent partir : sans liste, pas de corbeille.
  const confirmes = supprimer ? parseConfirmed(data?.corbeille) : null;
  if ((await g.modeOf(uid)) !== "hq") {
    throw new HttpsError("failed-precondition", "Ton mode de déploiement est « workflow » : choisis « HQ » dans l'écran Déploiement.");
  }
  const cap = DAILY_CAPS[origin];
  if ((await g.usedToday(uid, cap.kind)) >= cap.max) throw refusal("resource-exhausted", capMessage(origin), "plafond");
  if ((await g.lockUntil(uid)) > Date.now()) throw refusal("failed-precondition", LOCKED, "verrou");
  return { asked: raw, version, supprimer, confirmes, r: await g.repo(uid, admin) };
}

/** Qui lance : `origin` de la publication (`hq` depuis l'app, `ticket` pour un ticket automatique), auteur, tickets. */
export type Launcher = { origin: Origin; auteur: string; tickets: number[] | null; strict: boolean };

/**
 * Contrôles d'un lancement, sans écriture ni lecture du code des IA : cible (`deployTarget`), refus lisibles
 * (`details.raison`) : commit hors branche, ticket qui n'est pas la tête ou qui ferait reculer un compte, contrôles GitHub,
 * corbeille d'un retour arrière, comptes. Rend la cible et les comptes visés.
 */
export async function prepareLaunch(uid: string, admin: boolean, a: Asked, comptesDemandes: unknown, who: Launcher) {
  const { supprimer, confirmes, r } = a;
  const target = await deployTarget(uid, admin, r, { commit: a.asked, version: a.version, comptes: comptesDemandes }, { strictFile: true, strict: who.strict });
  const { info } = target;
  if (info.refus) throw refusal("failed-precondition", info.refus, "commit");
  if (who.origin === "ticket") {
    const why = ticketRefusal(info, target.retour, target.versionRemplacee);
    if (why) throw refusal("failed-precondition", why, "commit");
  }
  if (target.refusControles) {
    throw refusal("failed-precondition", target.refusControles, info.checks.etat === "en_cours" ? "controles_en_cours" : "controles");
  }
  if (!info.src) throw refusal("failed-precondition", `Aucun commit ne touche src/ jusqu'à ${info.sha7}.`, "commit");
  if (target.retour && supprimer) {
    throw new HttpsError("invalid-argument", "Retour arrière : la corbeille n'est jamais proposée (les IA plus récentes restent sur le site).");
  }
  const accounts = target.comptes.map((c) => ({ farmerId: c.farmerId, nom: c.name }));
  if (!accounts.length) throw new HttpsError("failed-precondition", "Aucun compte Leek Wars : ajoute-en un dans Équipe.");
  if (accounts.length > MAX_ACCOUNTS) {
    throw new HttpsError("failed-precondition", `${accounts.length} comptes : HQ en déploie ${MAX_ACCOUNTS} au plus à la fois.`);
  }
  for (const id of Object.keys(confirmes ?? {})) {
    if (!accounts.some((c) => String(c.farmerId) === id)) throw new HttpsError("invalid-argument", "Liste de la corbeille refusée : compte inconnu.");
  }
  return { target, accounts, src: info.src };
}

/**
 * Lance un déploiement par HQ (cœur de `startDeploy` et de la tâche `ticketLaunch`) : contrôles (`prepareLaunch`), numéro
 * (compteur fusionné avec `publications.json`), `deployments/{id}`, une tâche par compte visé. `id` : identifiant réservé
 * par `reserveTicket` (sinon un nouveau). Retour arrière : numéro de la version gardé, `retour: true`, version remplacée par
 * compte, jamais de corbeille.
 */
export async function launchDeploy(uid: string, admin: boolean, a: Asked, comptesDemandes: unknown, who: Launcher, id?: string) {
  const started = Date.now();
  const { supprimer, confirmes, r } = a;
  const db = getFirestore();
  const lockRef = db.doc(userLockPath(uid));
  const { target, accounts, src } = await prepareLaunch(uid, admin, a, comptesDemandes, who);
  const { info } = target;
  const local = await readSources(r, info);

  // Empreinte des sources : le numéro ne monte que si le code des IA change.
  let hash: string;
  try {
    hash = hashSources(await readBlobs(r, local.files, started + 240_000, local.compilation?.options));
  } catch (e: any) {
    console.error(`Déploiement : code de ${info.sha7} illisible`, e?.message ?? e);
    throw e instanceof HttpsError ? e : new HttpsError("failed-precondition", String(e?.message ?? e));
  }

  const counterRef = db.doc(`deployCounters/${uid}`);
  const ref = id ? db.doc(`deployments/${id}`) : db.collection("deployments").doc();
  // Fichiers de src/ changés depuis la dernière version numérotée (build si réglage seul), lus hors transaction ; null si
  // illisibles. La transaction ne s'en sert que si la dernière version n'a pas changé entre-temps.
  const before = mergeCounter((await counterRef.get()).data() as Counter ?? null, target.entries ?? []);
  const changed = await changedSince(r, before.lastCommit, src.sha);
  const cap = DAILY_CAPS[who.origin];
  const quotaRef = db.doc(`usage/${cap.kind}-${uid}-${today()}`);
  const comptes = Object.fromEntries(accounts.map((c) => {
    const online = target.enLigne.get(c.farmerId);
    return [String(c.farmerId), {
      nom: c.nom, etat: "en attente", dossiers: 0, creees: 0, maj: 0, inchangees: 0, aEcrire: null, faits: 0, fichierVersion: null, erreur: null,
      corbeille: null, enLigneAvant: online ? online.commit.slice(0, 7) : null, versionRemplacee: target.parCompte[String(c.farmerId)] ?? null,
    }];
  }));
  const numero = await db.runTransaction(async (t) => {
    const [lock, quota, counterDoc, self] = await Promise.all([t.get(lockRef), t.get(quotaRef), t.get(counterRef), t.get(ref)]);
    if (self.exists) throw new HttpsError("already-exists", `Déploiement ${ref.id} déjà lancé.`);
    if (lockBlocks({ until: lock.get("until"), deploymentId: lock.get("deploymentId") }, ref.id, Date.now())) {
      throw refusal("failed-precondition", LOCKED, "verrou");
    }
    const used = Number(quota.get("calls") ?? 0);
    if (used >= cap.max) throw refusal("resource-exhausted", capMessage(who.origin), "plafond");
    // Verrou expiré d'un déploiement resté en cours (tâche arrêtée) : ses comptes non finis passent en échec.
    const previous = lock.get("deploymentId");
    const stale = typeof previous === "string" && previous !== ref.id ? await t.get(db.doc(`deployments/${previous}`)) : null;
    // Un seul numéroteur : les numéros du workflow (publications.json) rejoignent le compteur avant de numéroter.
    const counter = mergeCounter(counterDoc.exists ? (counterDoc.data() as Counter) : null, target.entries ?? []);
    const next = nextNumber(counter, src.sha, hash, counter.lastCommit === before.lastCommit ? changed : null);
    if (stale?.exists && stale.get("etat") === "en cours") {
      const update: Record<string, unknown> = { etat: "échec", endedAt: FieldValue.serverTimestamp() };
      for (const [id, c] of Object.entries(stale.get("comptes") ?? {}) as [string, any][]) {
        if (!FINAL_STATES.includes(c?.etat)) {
          update[`comptes.${id}.etat`] = "échec";
          update[`comptes.${id}.erreur`] = "Interrompu : délai dépassé avant la fin de ce compte.";
        }
      }
      t.update(stale.ref, update);
    }
    t.set(quotaRef, { calls: used + 1, uid }, { merge: true });
    t.set(counterRef, {
      ...next.counter, mergedAt: FieldValue.serverTimestamp(), ...(counterDoc.exists ? {} : { importedAt: FieldValue.serverTimestamp() }),
    }, { merge: true });
    t.set(lockRef, { deploymentId: ref.id, until: Date.now() + USER_LOCK_MS, uid });
    t.set(ref, {
      ownerUid: uid, admin, repo: r.name, branche: info.branche, commit: info.commit, sha7: info.sha7,
      srcCommit: src.sha, srcSha7: src.sha.slice(0, 7), srcSubject: src.subject.slice(0, 500), srcMessage: src.message.slice(0, 10_000),
      srcCommittedAt: src.committedAt, titre: (info.titre ?? src.subject).slice(0, 300), numero: next.number, build: next.build, hash,
      etat: "en cours", comptes, ordre: accounts.map((c) => c.farmerId), supprimer, corbeilleConfirmee: confirmes, createdAt: FieldValue.serverTimestamp(), endedAt: null,
      origin: who.origin, auteur: who.auteur, ...(who.tickets ? { tickets: who.tickets } : {}),
      dejaPubliee: target.dejaPubliee, retour: target.retour, versionRemplacee: target.versionRemplacee,
    });
    return next.number;
  });

  // Une tâche par compte ; la file n'en joue qu'une à la fois (tous éleveurs confondus).
  try {
    const queue = getFunctions().taskQueue<{ deploymentId: string; farmerId: number }>(QUEUE);
    for (const c of accounts) {
      await queue.enqueue({ deploymentId: ref.id, farmerId: c.farmerId }, { id: `${ref.id}-${c.farmerId}`, dispatchDeadlineSeconds: TASK_TIMEOUT_S + 60 });
    }
  } catch (e: any) {
    console.error(`Déploiement ${ref.id} : mise en file impossible`, e?.message ?? e);
    const msg = "Mise en file du déploiement impossible (Cloud Tasks) : réessaie plus tard.";
    await abandon(ref.id, uid, msg);
    throw new HttpsError("unavailable", msg);
  }
  return { id: ref.id, numero, retour: target.retour, versionRemplacee: target.versionRemplacee, comptes: accounts.map((c) => c.farmerId) };
}

/**
 * Lance le déploiement par HQ du commit `commit` (celui de l'aperçu), ou de la version `version` (retour arrière), sur les
 * comptes `comptes` de l'appelant (tous par défaut). Rend l'id du déploiement, son numéro de version, `retour`, la version
 * remplacée et les comptes visés ; l'écriture se fait ensuite, compte par compte, dans `deployAccount`.
 */
export const startDeploy = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], timeoutSeconds: 300 }, async (req) => {
  const uid = await requireMember(req);
  const admin = req.auth?.token.admin === true;
  const asked = await startGate(uid, admin, req.data);
  const email = req.auth?.token.email;
  const auteur = typeof email === "string" && email ? email.slice(0, 200) : uid;
  return await launchDeploy(uid, admin, asked, req.data?.comptes, { origin: "hq", auteur, tickets: null, strict: false });
});

/**
 * Réserve le verrou de l'éleveur pour le déploiement `id` d'un ticket, avant de mettre sa tâche en file : un autre lancement
 * (ticket ou app) est refusé (409) jusqu'à ce que la tâche lance le déploiement ou rende la réservation. Refus si un
 * déploiement est en cours ou si le plafond des tickets est atteint.
 */
export async function reserveTicket(uid: string, id: string) {
  const db = getFirestore();
  const lockRef = db.doc(userLockPath(uid));
  const quotaRef = db.doc(`usage/${DAILY_CAPS.ticket.kind}-${uid}-${today()}`);
  await db.runTransaction(async (t) => {
    const [lock, quota] = await Promise.all([t.get(lockRef), t.get(quotaRef)]);
    if (lockBlocks({ until: lock.get("until"), deploymentId: lock.get("deploymentId") }, id, Date.now())) {
      throw refusal("failed-precondition", LOCKED, "verrou");
    }
    if (Number(quota.get("calls") ?? 0) >= DAILY_CAPS.ticket.max) throw refusal("resource-exhausted", capMessage("ticket"), "plafond");
    t.set(lockRef, { deploymentId: id, until: Date.now() + RESERVATION_MS, uid, reservation: true });
  });
}

/** Rend la réservation de `id` si son déploiement n'a pas été créé (tâche refusée, en échec, ou jamais mise en file). */
export async function releaseReservation(uid: string, id: string) {
  const db = getFirestore();
  try {
    await db.runTransaction(async (t) => {
      const [lock, dep] = await Promise.all([t.get(db.doc(userLockPath(uid))), t.get(db.doc(`deployments/${id}`))]);
      if (lock.get("deploymentId") === id && !dep.exists) t.update(lock.ref, { until: 0 });
    });
  } catch (e: any) {
    console.error(`Déploiement ${id} : réservation du verrou non rendue (elle expire seule)`, e?.message ?? e);
  }
}

/** Déploiement abandonné avant toute écriture : comptes en échec, verrou rendu. */
async function abandon(id: string, uid: string, erreur: string) {
  const db = getFirestore();
  try {
    await db.runTransaction(async (t) => {
      const [dep, lock] = await Promise.all([t.get(db.doc(`deployments/${id}`)), t.get(db.doc(userLockPath(uid)))]);
      const update: Record<string, unknown> = { etat: "échec", endedAt: FieldValue.serverTimestamp() };
      for (const k of Object.keys(dep.get("comptes") ?? {})) {
        update[`comptes.${k}.etat`] = "échec";
        update[`comptes.${k}.erreur`] = erreur;
      }
      t.update(dep.ref, update);
      if (lock.get("deploymentId") === id) t.update(lock.ref, { until: 0 });
    });
  } catch (e: any) {
    console.error(`Déploiement ${id} : abandon non enregistré`, e?.message ?? e);
  }
}

/** Requête d'écriture Leek Wars ; refus `rate_limit` (requête non jouée) : nouvel essai après 2, 4 puis 8 s. */
async function lwWrite(farmerId: number, path: string, body: object, method: "POST" | "DELETE" = "POST"): Promise<any> {
  for (let attempt = 0; ; attempt++) {
    try {
      return await lwAuth(farmerId, method, path, body);
    } catch (e: any) {
      const limited = e instanceof LwError && (e.status === 429 || e.code === "rate_limit");
      if (!limited || attempt >= RATE_LIMIT_RETRIES) throw e;
      console.error(`Déploiement : ${path} limité par Leek Wars, nouvel essai`, e.message);
      await new Promise((res) => setTimeout(res, 2000 * 2 ** attempt));
    }
  }
}

type Progress = { dossiers: number; creees: number; maj: number; faits: number };

/**
 * Bilan de la corbeille d'un compte (`comptes.{id}.corbeille`) : IA et dossiers mis à la corbeille, IA gardées (poireaux),
 * dossiers gardés (non vides), échecs, refus (plafond). Absent (null) si la corbeille n'a pas été demandée.
 */
type TrashReport = {
  aSupprimer: number; supprimees: number; dossiersSupprimes: number; gardees: number; dossiersGardes: number; erreurs: number;
  echecs: string[]; refus: string | null;
  /** Chemins recalculés par la tâche mais absents de la confirmation : laissés sur le site (20 cités au plus). */
  nonConfirmees: number; nonConfirmeesChemins: string[];
};

/**
 * Met à la corbeille ce que `trash` liste (calculé par la tâche au moment d'écrire), IA d'abord puis dossiers des plus
 * profonds aux moins profonds (`ai/delete`, `ai-folder/delete`, DELETE {path}). Un dossier dont une IA n'a pas pu partir
 * est gardé (`emptyFolders` refait). Un échec est compté et la suite continue, jusqu'à `MAX_TRASH_ERRORS`.
 */
async function emptyTrash(
  farmerId: number, trash: Trash, remoteFiles: string[], kept: { files: string[]; folders: string[] }, rep: TrashReport,
  onDone: () => Promise<void>, deadline: number,
): Promise<void> {
  if (trash.refus) return;
  const failed = new Set<string>();
  const attempt = async (service: string, path: string): Promise<boolean> => {
    if (Date.now() > deadline) throw new HttpsError("deadline-exceeded", "Temps écoulé pendant la mise à la corbeille : relance le déploiement.");
    try {
      await lwWrite(farmerId, service, { path }, "DELETE");
      return true;
    } catch (e: any) {
      console.error(`Déploiement : ${service} ${path} refusé sur le compte ${farmerId}`, e?.message ?? e);
      rep.erreurs++;
      if (rep.echecs.length < 20) rep.echecs.push(`${path} : ${toHttps(e).message}`.slice(0, 300));
      return false;
    }
  };
  for (const path of trash.ia) {
    if (rep.erreurs >= MAX_TRASH_ERRORS) {
      failed.add(path);
      continue;
    }
    if (await attempt("ai/delete", path)) {
      rep.supprimees++;
      await onDone();
    } else {
      failed.add(path);
    }
  }
  // Dossiers recalculés : une IA restée (échec) garde son dossier et ses parents.
  const files = [...remoteFiles.filter((f) => !trash.ia.includes(f) || failed.has(f)), ...kept.files];
  const { vides, nonVides } = emptyFolders(trash.dossiers, files, kept.folders);
  rep.dossiersGardes += nonVides.length;
  for (const path of vides) {
    if (rep.erreurs >= MAX_TRASH_ERRORS) break;
    if (await attempt("ai-folder/delete", path)) {
      rep.dossiersSupprimes++;
      await onDone();
    }
  }
  if (rep.erreurs >= MAX_TRASH_ERRORS) {
    rep.echecs.push(`${MAX_TRASH_ERRORS} échecs : HQ a arrêté la mise à la corbeille de ce compte.`);
  }
}

/** Écrit un compte. Rend les compteurs et l'erreur éventuelle ; ne lève pas sur une erreur de Leek Wars ou de GitHub. */
async function writeAccount(dep: DocumentSnapshot, farmerId: number, deadline: number) {
  const db = getFirestore();
  const key = `comptes.${farmerId}`;
  const p: Progress = { dossiers: 0, creees: 0, maj: 0, faits: 0 };
  let fichierVersion: "écrit" | "inchangé" | null = null;
  let iaFinies = false;
  let corbeille: TrashReport | null = null;
  try {
    const r = await requireRepo(dep.get("ownerUid"), dep.get("admin") === true);
    const sha = String(dep.get("commit"));
    const commit = await gh(r, `/commits/${enc(sha)}`);
    if (commit?.sha !== sha) throw new HttpsError("failed-precondition", `Commit ${sha.slice(0, 7)} introuvable sur GitHub.`);
    const local = await readSources(r, { tree: String(commit.commit?.tree?.sha), sha7: sha.slice(0, 7) });
    const code = await readBlobs(r, local.files, deadline, local.compilation?.options);
    if (hashSources(code) !== dep.get("hash")) throw new HttpsError("failed-precondition", "Le code lu sur GitHub diffère de celui du lancement.");
    const { remote, remoteCode, treeLeekAis } = await readAccount(farmerId, local, deadline);
    const plan = planOf(local, code, remote, remoteCode);
    const actions = actionsOf(plan);
    // Corbeille confirmée par l'éleveur : liste recalculée ici, au moment d'écrire, puis réduite aux chemins qu'il a vus
    // (empreintes rangées par startDeploy). Lecture impossible : la corbeille est refusée (rien n'est supprimé) et le
    // code est quand même écrit.
    let trash: Trash | null = null;
    let nonConfirmees: string[] = [];
    if (dep.get("supprimer") === true) {
      try {
        const confirmed = new Set<string>((dep.get(`corbeilleConfirmee.${farmerId}`) ?? []) as string[]);
        ({ trash, nonConfirmees } = confirmedOnly(await trashOfAccount(farmerId, plan, remote, local, code, treeLeekAis), confirmed));
      } catch (e: any) {
        console.error(`Déploiement ${dep.id} : corbeille du compte ${farmerId} non calculée`, e?.message ?? e);
        trash = { ia: [], dossiers: [], gardees: [], dossiersGardes: [], refus: `Corbeille non faite : ${toHttps(e).message}` };
      }
    }
    if (trash) {
      corbeille = {
        aSupprimer: trash.refus ? 0 : trash.ia.length + trash.dossiers.length, supprimees: 0, dossiersSupprimes: 0,
        gardees: trash.gardees.length, dossiersGardes: trash.dossiersGardes.length, erreurs: 0, echecs: [], refus: trash.refus,
        nonConfirmees: trash.refus ? 0 : nonConfirmees.length, nonConfirmeesChemins: trash.refus ? [] : nonConfirmees.slice(0, 20),
      };
    }
    await dep.ref.update({
      [`${key}.inchangees`]: plan.inchangees, [`${key}.aEcrire`]: actions.length + 1 + (corbeille?.aSupprimer ?? 0),
      ...(corbeille ? { [`${key}.corbeille`]: corbeille } : {}),
    });

    for (const a of actions) {
      if (Date.now() > deadline) throw new HttpsError("deadline-exceeded", "Temps écoulé : relance le déploiement, seul ce qui diffère sera écrit.");
      if (a.kind === "dossier") {
        await lwWrite(farmerId, "ai-folder/create", { path: a.path });
        p.dossiers++;
      } else {
        let path = a.path;
        if (a.kind === "creer") {
          const created = await lwWrite(farmerId, "ai/create", { ...folderAndName(a.path), version: 4 });
          if (!created?.path) throw new Error(`Leek Wars n'a pas rendu le chemin de la nouvelle IA ${a.path}.`);
          path = normalizeAiPath(created.path);
          if (path !== a.path) throw new Error(`Leek Wars a créé ${JSON.stringify(path.slice(0, 200))} au lieu de ${a.path} : rien n'y est écrit.`);
        }
        await lwWrite(farmerId, "ai/write", { path, code: code[a.path] });
        if (a.kind === "creer") p.creees++;
        else p.maj++;
      }
      p.faits++;
      if (p.faits % PROGRESS_EVERY === 0) await dep.ref.update({ [`${key}.faits`]: p.faits, [`${key}.dossiers`]: p.dossiers, [`${key}.creees`]: p.creees, [`${key}.maj`]: p.maj });
    }

    iaFinies = true;

    // Corbeille après les écritures et avant DEPLOYED.ts (ordre de deployLocalAis).
    if (trash && corbeille) {
      const rep = corbeille;
      await emptyTrash(
        farmerId, trash, remote.files, { files: local.files.map((f) => f.path), folders: [...remote.folders, ...local.folders] }, rep,
        async () => {
          p.faits++;
          if (p.faits % PROGRESS_EVERY === 0) await dep.ref.update({ [`${key}.faits`]: p.faits, [`${key}.corbeille`]: rep });
        },
        deadline,
      );
    }

    // DEPLOYED.ts en dernier : réécrit seulement si sa constante change (même version : rien à écrire).
    const content = buildRelease(
      { commit: dep.get("srcCommit"), subject: dep.get("srcSubject") ?? "", message: dep.get("srcMessage") ?? "" },
      String(dep.get("branche") ?? ""), { now: Date.now() / 1000, number: dep.get("numero"), build: buildOfDep(dep) },
    );
    let releasePath = remote.files.find(isReleaseFile) ?? null;
    let current: string | null = null;
    if (releasePath) {
      const ai = await lwAuth(farmerId, "POST", "ai/read", { path: releasePath });
      current = typeof ai?.code === "string" ? ai.code : null;
    } else {
      const created = await lwWrite(farmerId, "ai/create", { folder: "", name: RELEASE_FILE, version: 4 });
      releasePath = normalizeAiPath(created?.path || RELEASE_FILE);
    }
    if (releaseLine(current) === releaseLine(content)) {
      fichierVersion = "inchangé";
    } else {
      await lwWrite(farmerId, "ai/write", { path: releasePath, code: content });
      fichierVersion = "écrit";
    }
    p.faits++;
    return { ...p, iaFinies, fichierVersion, corbeille, erreur: null as string | null };
  } catch (e: any) {
    // Erreur de programmation : son message interne reste dans le journal du serveur.
    const bug = e instanceof TypeError || e instanceof ReferenceError || e instanceof RangeError;
    const erreur = bug ? "Erreur inattendue du serveur." : toHttps(e).message;
    console.error(`Déploiement ${dep.id} : compte ${farmerId} arrêté après ${p.faits} écriture(s)`, erreur, e);
    return { ...p, iaFinies, fichierVersion, corbeille, erreur };
  }
}

/**
 * Publication du compte (champs de `publications.json`, plus `origin`, `actor`, `rollback_of`, `tickets`), sauf si sa dernière
 * publication est déjà cette version : celle vue au lancement toutes origines confondues (`enLigneAvant`), sinon, pour un
 * déploiement d'avant ce champ, la dernière publiée par HQ (`lastPublished`).
 */
async function recordPublication(dep: DocumentSnapshot, farmerId: number, nom: string, p: Progress, trash: TrashReport | null) {
  const db = getFirestore();
  const uid = String(dep.get("ownerUid"));
  const counterRef = db.doc(`deployCounters/${uid}`);
  const srcSha7 = String(dep.get("srcSha7"));
  const now = Math.trunc(Date.now() / 1000);
  const entry = dep.get(`comptes.${farmerId}`) ?? {};
  const rollbackOf = Number.isInteger(entry.versionRemplacee) ? entry.versionRemplacee : null;
  const tickets = dep.get("tickets");
  await db.runTransaction(async (t) => {
    const counter = await t.get(counterRef);
    const before = "enLigneAvant" in entry ? entry.enLigneAvant : counter.get(`lastPublished.${farmerId}`);
    if (before === srcSha7) return;
    const message = String(dep.get("srcMessage") ?? "");
    t.set(db.doc(`publications/hq-${dep.id}-${farmerId}`), {
      id: srcSha7, number: dep.get("numero"), build: buildOfDep(dep), account: nom, published_at: now,
      published_at_iso: new Date(now * 1000).toISOString().replace(/\.\d{3}Z$/, "Z"),
      commit: dep.get("srcCommit"), committed_at: dep.get("srcCommittedAt") ?? null, subject: dep.get("srcSubject") ?? "", message,
      has_strategy_section: hasStrategySection(message), dirty: false, dirty_files: [],
      changes: { created: p.creees, updated: p.maj, deleted_files: trash?.supprimees ?? 0, deleted_folders: trash?.dossiersSupprimes ?? 0 },
      ownerUid: uid, farmerId, deploymentId: dep.id, source: "hq", origin: dep.get("origin") === "ticket" ? "ticket" : "hq",
      actor: typeof dep.get("auteur") === "string" ? dep.get("auteur") : null, rollback_of: rollbackOf,
      ...(Array.isArray(tickets) ? { tickets } : {}),
    });
    t.set(counterRef, { lastPublished: { [farmerId]: srcSha7 } }, { merge: true });
  });
}

/** Build d'un déploiement (46.1 → 1) ; 0 pour un déploiement d'avant ce champ. */
const buildOfDep = (dep: DocumentSnapshot): number => {
  const b = dep.get("build");
  return Number.isSafeInteger(b) && b > 0 && b <= 100_000 ? b : 0;
};

/**
 * Fichiers de `src/` changés entre deux commits (API compare de GitHub), ou null : pas de commit de départ, même commit,
 * réponse illisible ou liste tronquée (300 fichiers au plus) : la version prend alors un nouveau numéro.
 */
async function changedSince(r: Repo, from: string | null, to: string): Promise<string[] | null> {
  if (!from || !SHA40_RE.test(from) || from === to) return null;
  try {
    const cmp = await gh<any>(r, `/compare/${from}...${to}`, {}, 5_000_000);
    // Seulement un commit en avance sur la dernière version : un retour en arrière ou un historique réécrit ne compare pas
    // les deux versions (la liste partirait de l'ancêtre commun).
    if (cmp?.status !== "ahead") return null;
    const files: any[] = Array.isArray(cmp?.files) ? cmp.files : [];
    if (files.length >= 300) return null;
    const paths = files.flatMap((f) => [f?.filename, f?.previous_filename]).filter((x): x is string => typeof x === "string");
    const src = paths.filter((x) => x.startsWith("src/"));
    return src.length ? src : null;
  } catch (e: any) {
    console.error(`Déploiement : fichiers changés depuis ${from.slice(0, 7)} illisibles`, e?.message ?? e);
    return null;
  }
}
const SHA40_RE = /^[0-9a-f]{40}$/;

/** Déploie un compte d'un déploiement. Tâche rejouée (même id) : un compte fini n'est pas repris. */
async function runAccount(deploymentId: string, farmerId: number, lastAttempt: boolean) {
  const db = getFirestore();
  const depRef = db.doc(`deployments/${deploymentId}`);
  const key = `comptes.${farmerId}`;
  const dep = await depRef.get();
  const entry = dep.get(key);
  if (!dep.exists || !entry) {
    console.error(`Déploiement ${deploymentId} : compte ${farmerId} inconnu, tâche ignorée`);
    return;
  }
  if (FINAL_STATES.includes(entry.etat)) return;
  const uid = String(dep.get("ownerUid"));
  const fail = (erreur: string) => depRef.update({ [`${key}.etat`]: "échec", [`${key}.erreur`]: erreur, [`${key}.finiAt`]: FieldValue.serverTimestamp() });

  // Propriété vérifiée avant toute session Leek Wars.
  const account = await db.doc(`accounts/${farmerId}`).get();
  if (ownedFarmerId(account.id, account.data(), uid) === null) {
    console.error(`Déploiement ${deploymentId} : compte ${farmerId} écarté (propriétaire ou identifiant incohérent)`);
    await fail("Compte écarté : il n'appartient pas à l'auteur du déploiement.");
    return;
  }
  const accountLock = db.doc(accountLockPath(farmerId));
  const userLock = db.doc(userLockPath(uid));
  const go = await db.runTransaction(async (t) => {
    const lock = await t.get(userLock);
    // Un autre déploiement a pris le verrou (celui-ci avait expiré) : ce compte n'est plus à écrire.
    if (lock.get("deploymentId") !== deploymentId) return false;
    t.set(accountLock, { deploymentId, until: Date.now() + ACCOUNT_LOCK_MS });
    t.update(userLock, { until: Date.now() + USER_LOCK_MS });
    t.update(depRef, { [`${key}.etat`]: "en cours", [`${key}.debutAt`]: FieldValue.serverTimestamp() });
    return true;
  });
  if (!go) {
    await fail("Interrompu : un autre déploiement a commencé avant ce compte.");
    return;
  }
  // Verrou du compte rendu en fin de travail ou au dernier essai ; si l'essai plante et qu'un autre suit, il reste posé.
  let release = lastAttempt;
  try {
    const res = await writeAccount(dep, farmerId, Date.now() + TASK_BUDGET_MS);
    const trashIssue = !!res.corbeille && (res.corbeille.erreurs > 0 || res.corbeille.refus !== null);
    const etat: AccountState = accountState(res.faits, res.erreur, trashIssue);
    const deleted = (res.corbeille?.supprimees ?? 0) + (res.corbeille?.dossiersSupprimes ?? 0);
    // Comme push.mjs : publication enregistrée dès que les IA sont écrites, même si DEPLOYED.ts échoue ensuite.
    if (res.iaFinies && res.creees + res.maj + deleted > 0) {
      try {
        await recordPublication(dep, farmerId, String(entry.nom ?? account.get("name") ?? farmerId), res, res.corbeille);
      } catch (e: any) {
        console.error(`Déploiement ${deploymentId} : publication du compte ${farmerId} non enregistrée`, e?.message ?? e);
      }
    }
    await depRef.update({
      [`${key}.etat`]: etat, [`${key}.dossiers`]: res.dossiers, [`${key}.creees`]: res.creees, [`${key}.maj`]: res.maj,
      [`${key}.faits`]: res.faits, [`${key}.fichierVersion`]: res.fichierVersion, [`${key}.erreur`]: res.erreur,
      ...(res.corbeille ? { [`${key}.corbeille`]: res.corbeille } : {}),
      [`${key}.finiAt`]: FieldValue.serverTimestamp(),
    });
    release = true;
  } finally {
    if (release) await db.runTransaction(async (t) => {
      const l = await t.get(accountLock);
      if (l.get("deploymentId") === deploymentId) t.update(accountLock, { until: 0 });
    }).catch((e) => console.error(`Déploiement ${deploymentId} : verrou du compte ${farmerId} non libéré`, e));
  }
}

/** Compte non fini passé en échec (dernier essai d'une tâche en erreur). */
async function failIfUnfinished(deploymentId: string, farmerId: number, erreur: string) {
  const db = getFirestore();
  const ref = db.doc(`deployments/${deploymentId}`);
  await db.runTransaction(async (t) => {
    const c = (await t.get(ref)).get(`comptes.${farmerId}`);
    if (!c || FINAL_STATES.includes(c.etat)) return;
    t.update(ref, { [`comptes.${farmerId}.etat`]: "échec", [`comptes.${farmerId}.erreur`]: erreur, [`comptes.${farmerId}.finiAt`]: FieldValue.serverTimestamp() });
  }).catch((e) => console.error(`Déploiement ${deploymentId} : échec du compte ${farmerId} non enregistré`, e));
}

/** État global une fois tous les comptes finis ; verrou de l'éleveur rendu. */
async function finish(deploymentId: string) {
  const db = getFirestore();
  await db.runTransaction(async (t) => {
    const dep = await t.get(db.doc(`deployments/${deploymentId}`));
    if (!dep.exists || dep.get("etat") !== "en cours") return;
    const states = Object.values(dep.get("comptes") ?? {}).map((c: any) => c?.etat as AccountState);
    const etat = deploymentState(states);
    if (etat === "en cours") return;
    const lockRef = db.doc(userLockPath(String(dep.get("ownerUid"))));
    const lock = await t.get(lockRef);
    t.update(dep.ref, { etat, endedAt: FieldValue.serverTimestamp() });
    if (lock.get("deploymentId") === deploymentId) t.update(lockRef, { until: 0 });
  });
}

/**
 * Tâche d'un compte (Cloud Tasks) : une à la fois pour tout HQ, au débit de `slot()` (4 requêtes Leek Wars par seconde).
 * Un arrêt brutal (délai, plantage) est rejoué une fois ; la reprise ne réécrit que ce qui diffère.
 */
export const deployAccount = onTaskDispatched<{ deploymentId: string; farmerId: number }>(
  {
    secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], timeoutSeconds: TASK_TIMEOUT_S, memory: "512MiB",
    retryConfig: { maxAttempts: MAX_ATTEMPTS, minBackoffSeconds: BACKOFF_S, maxBackoffSeconds: BACKOFF_S },
    rateLimits: { maxConcurrentDispatches: 1 },
  },
  async (req) => {
    const deploymentId = String(req.data?.deploymentId ?? "");
    const farmerId = Number(req.data?.farmerId);
    if (!/^[A-Za-z0-9]{1,40}$/.test(deploymentId) || !Number.isInteger(farmerId)) {
      console.error("Déploiement : tâche mal formée ignorée", JSON.stringify(req.data).slice(0, 200));
      return;
    }
    const lastAttempt = Number(req.retryCount ?? 0) >= MAX_ATTEMPTS - 1;
    try {
      await runAccount(deploymentId, farmerId, lastAttempt);
    } catch (e: any) {
      console.error(`Déploiement ${deploymentId} : compte ${farmerId} en erreur (essai ${Number(req.retryCount ?? 0) + 1})`, e?.message ?? e);
      // Dernier essai : le compte passe en échec pour que le déploiement se termine ; sinon Cloud Tasks le rejoue.
      if (lastAttempt) await failIfUnfinished(deploymentId, farmerId, "Erreur du serveur pendant l'écriture : relance le déploiement.");
      throw e;
    } finally {
      await finish(deploymentId).catch((e) => console.error(`Déploiement ${deploymentId} : état final non écrit`, e));
    }
  },
);
