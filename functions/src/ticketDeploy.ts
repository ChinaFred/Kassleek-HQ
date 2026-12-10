import { createHash, timingSafeEqual } from "node:crypto";
import { onRequest, HttpsError } from "firebase-functions/v2/https";
import { onTaskDispatched } from "firebase-functions/v2/tasks";
import { defineSecret } from "firebase-functions/params";
import { getFirestore } from "firebase-admin/firestore";
import { getFunctions } from "firebase-admin/functions";
import { ACCOUNTS_KEY } from "./crypto";
import { LEEKWARS_GITHUB_TOKEN, quota, requireRepo } from "./github";
import {
  type Launcher, deployModeOf, launchDeploy, prepareLaunch, releaseReservation, reserveTicket, startGate,
} from "./hqDeployRun";

/**
 * Déploiement d'un ticket automatique par HQ (ADR-003). Le workflow « Ticket automatique » du dépôt d'IA de l'administrateur
 * (`scripts/tickets/traiter.mjs`), après avoir poussé ses tickets appliqués et posé le statut `tickets/tests` sur le commit,
 * appelle `POST /api/ticket-deploy` (réécriture Hosting) avec `Authorization: Bearer <TICKET_DEPLOY_TOKEN>` et
 * `{commit: sha 40, tickets: [numéros]}`. `ticketDeploy` répond vite : il contrôle (mode, plafonds, verrou, commit = tête
 * actuelle de la branche par défaut, contrôles GitHub verts, pas de retour arrière), réserve le verrou de l'administrateur et
 * met en file la tâche `ticketLaunch`, qui lit le code et lance le déploiement (`origin: "ticket"`, sans corbeille).
 * - `200 {mode: "workflow"}` : l'administrateur n'est pas en mode `hq`, le workflow lance lui-même `deploy-leek.yml` ;
 * - `200 {mode: "hq", deploymentId, numero}` : déploiement mis en file sur tous ses comptes ; `numero` : numéro déjà donné à
 *   ce commit, sinon null (fixé au lancement) ;
 * - `409 {error}` : un déploiement est déjà en cours ; `422 {error, enCours?}` : commit refusé (hors branche par défaut, plus
 *   la tête, retour arrière, contrôles pas verts ; `enCours: true` et « en cours » dans `error` seulement si les contrôles
 *   tournent encore, à réessayer) ;
 * - `429 {error}` : plafond (100 tentatives authentifiées ou 20 déploiements lancés par jour) ; `400` : entrée invalide ;
 *   `401` : jeton refusé ; `405` : autre méthode ; `500` : erreur du serveur ; `503` : administrateur inconnu, ou contrôles
 *   trop lents (plus de 45 s : rien n'est mis en file).
 * Jeton fixe distinct de `EXPORT_TOKEN` (un jeton de lecture ne déploie pas), créé par le workflow de déploiement de HQ,
 * jamais journalisé.
 */
export const TICKET_DEPLOY_TOKEN = defineSecret("TICKET_DEPLOY_TOKEN");

const SHA40 = /^[0-9a-f]{40}$/;
const MAX_TICKETS = 50;
/** Tentatives authentifiées par jour (refusées comprises) : le jeton ne peut pas marteler GitHub ni Firestore. */
export const TICKET_ATTEMPTS_PER_DAY = 100;
const QUEUE = "ticketLaunch";
/**
 * Au-delà, rien n'est mis en file (503) : la réécriture Hosting coupe à 60 s, le workflow du ticket aurait reçu une erreur
 * alors que le déploiement partirait quand même.
 */
const SYNC_BUDGET_MS = 45_000;

/** Jeton comparé en temps constant, sur l'empreinte SHA-256 (même longueur quel que soit le texte reçu). */
export function tokenMatches(header: string | undefined, token: string): boolean {
  const given = /^Bearer (.+)$/.exec(header ?? "")?.[1] ?? "";
  if (token.length < 32) return false;
  const h = (s: string) => createHash("sha256").update(s, "utf8").digest();
  return timingSafeEqual(h(given), h(token));
}

/** Corps validé strictement : exactement `commit` (sha de 40 caractères) et `tickets` (1 à 50 numéros distincts) ; sinon null. */
export function parseTicketBody(body: unknown): { commit: string; tickets: number[] } | null {
  if (body === null || typeof body !== "object" || Array.isArray(body)) return null;
  const keys = Object.keys(body);
  if (keys.length !== 2 || !keys.includes("commit") || !keys.includes("tickets")) return null;
  const { commit, tickets } = body as { commit: unknown; tickets: unknown };
  if (typeof commit !== "string" || !SHA40.test(commit)) return null;
  if (!Array.isArray(tickets) || tickets.length === 0 || tickets.length > MAX_TICKETS) return null;
  if (!tickets.every((t) => Number.isSafeInteger(t) && t > 0) || new Set(tickets).size !== tickets.length) return null;
  return { commit, tickets: [...tickets].sort((a, b) => a - b) };
}

/** Code HTTP d'un refus (`details.raison`, ou plafond des tentatives) ; null : erreur interne (500). */
export function statusOf(e: unknown): number | null {
  if (!(e instanceof HttpsError)) return null;
  switch ((e.details as any)?.raison) {
    case "verrou": return 409;
    case "plafond": return 429;
    case "commit": case "controles": case "controles_en_cours": return 422;
    default: return e.code === "resource-exhausted" ? 429 : null;
  }
}

/** Qui lance un ticket : auteur lisible et tickets. */
function launcher(tickets: number[]): Launcher & { label: string } {
  const label = `ticket${tickets.length > 1 ? "s" : ""} ${tickets.map((t) => `#${t}`).join(", ")}`;
  return { origin: "ticket", auteur: `Ticket automatique (${label})`.slice(0, 200), tickets, strict: true, label };
}

async function adminUidOf(): Promise<string | null> {
  const uid = (await getFirestore().doc("config/admin").get()).get("uid");
  return typeof uid === "string" ? uid : null;
}

export const ticketDeploy = onRequest(
  {
    secrets: [TICKET_DEPLOY_TOKEN, LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], invoker: "public", maxInstances: 3, concurrency: 1,
    timeoutSeconds: 120, memory: "512MiB",
  },
  async (req, res) => {
    const started = Date.now();
    res.set("Cache-Control", "private, no-store");
    if (req.method !== "POST") {
      res.status(405).json({ error: "POST seulement" });
      return;
    }
    if (!tokenMatches(req.get("authorization"), TICKET_DEPLOY_TOKEN.value())) {
      console.warn(`Déploiement d'un ticket : jeton refusé (${req.ip})`);
      res.status(401).json({ error: "Jeton absent ou refusé" });
      return;
    }
    try {
      // Compté dès l'authentification, avant toute autre lecture : les tentatives refusées (400, 409, 422) comptent aussi.
      await quota("jeton", "ticketdeploy", TICKET_ATTEMPTS_PER_DAY, `Plafond de ${TICKET_ATTEMPTS_PER_DAY} demandes de déploiement de ticket par jour atteint.`);
    } catch (e: any) {
      const status = statusOf(e) ?? 500;
      console.error(`Déploiement d'un ticket refusé (${status})`, e?.message ?? e);
      res.status(status).json({ error: status === 429 ? String(e.message).slice(0, 300) : "Déploiement impossible" });
      return;
    }
    const body = req.is("application/json") ? parseTicketBody(req.body) : null;
    if (!body) {
      res.status(400).json({ error: "Corps attendu : {commit: sha de 40 caractères, tickets: [numéros]}" });
      return;
    }
    try {
      const adminUid = await adminUidOf();
      if (!adminUid) {
        console.error("Déploiement d'un ticket : administrateur inconnu (config/admin)");
        res.status(503).json({ error: "Administrateur inconnu" });
        return;
      }
      if ((await deployModeOf(adminUid)) !== "hq") {
        res.status(200).json({ mode: "workflow" });
        return;
      }
      const who = launcher(body.tickets);
      // Contrôles rapides (quelques requêtes GitHub, aucune lecture du code) : refus rendus au workflow du ticket.
      const asked = await startGate(adminUid, true, { commit: body.commit, supprimer: false }, undefined, "ticket");
      const { target } = await prepareLaunch(adminUid, true, asked, undefined, who);
      // Lecture du code et lancement dans la tâche : la réécriture Hosting coupe à 60 s.
      if (Date.now() - started > SYNC_BUDGET_MS) {
        console.error(`Déploiement d'un ticket : contrôles trop lents (${Math.round((Date.now() - started) / 1000)} s), rien n'est mis en file`);
        res.status(503).json({ error: "GitHub trop lent : rien n'est mis en file, déploie depuis HQ." });
        return;
      }
      const id = getFirestore().collection("deployments").doc().id;
      await reserveTicket(adminUid, id);
      try {
        await getFunctions().taskQueue(QUEUE).enqueue(
          { deploymentId: id, commit: body.commit, tickets: body.tickets }, { id: `ticket-${id}`, dispatchDeadlineSeconds: 360 },
        );
      } catch (e: any) {
        console.error(`Déploiement d'un ticket : mise en file de ${id} impossible`, e?.message ?? e);
        await releaseReservation(adminUid, id);
        throw new HttpsError("unavailable", "Mise en file impossible (Cloud Tasks).");
      }
      console.log(`Déploiement d'un ticket : ${id} mis en file pour ${who.label} (commit ${body.commit.slice(0, 7)})`);
      res.status(200).json({ mode: "hq", deploymentId: id, numero: target.numero });
    } catch (e: any) {
      const status = statusOf(e);
      console.error(`Déploiement d'un ticket refusé (${status ?? 500})`, e?.message ?? e);
      if (status === null) {
        res.status(500).json({ error: "Déploiement impossible" });
        return;
      }
      const enCours = (e.details as any)?.raison === "controles_en_cours";
      res.status(status).json({ error: String(e.message).slice(0, 300), ...(enCours ? { enCours: true } : {}) });
    }
  },
);

/** Refus définitif d'un lancement (rejouer ne changerait rien) : journalisé, pas de nouvel essai. */
const definitive = (e: unknown) =>
  statusOf(e) !== null || (e instanceof HttpsError && ["failed-precondition", "invalid-argument", "not-found", "already-exists"].includes(e.code));

/**
 * Tâche d'un ticket : relit et recontrôle tout (`launchDeploy`, avec l'id réservé), lit le code des IA, numérote et met en
 * file une tâche par compte. Refus ou échec : journalisé (`console.error`) et réservation du verrou rendue ; une erreur
 * passagère (GitHub, Firestore) est rejouée une fois.
 */
export const ticketLaunch = onTaskDispatched<{ deploymentId: string; commit: string; tickets: number[] }>(
  {
    secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], timeoutSeconds: 300, memory: "512MiB",
    retryConfig: { maxAttempts: 2, minBackoffSeconds: 60, maxBackoffSeconds: 60 },
    rateLimits: { maxConcurrentDispatches: 1 },
  },
  async (req) => {
    const id = String(req.data?.deploymentId ?? "");
    const body = parseTicketBody({ commit: req.data?.commit, tickets: req.data?.tickets });
    if (!/^[A-Za-z0-9]{1,40}$/.test(id) || !body) {
      console.error("Déploiement d'un ticket : tâche mal formée ignorée", JSON.stringify(req.data).slice(0, 200));
      return;
    }
    const who = launcher(body.tickets);
    const adminUid = await adminUidOf();
    if (!adminUid) {
      console.error(`Déploiement d'un ticket ${id} : administrateur inconnu (config/admin), ${who.label} non déployé(s)`);
      return;
    }
    const lastAttempt = Number(req.retryCount ?? 0) >= 1;
    try {
      if ((await getFirestore().doc(`deployments/${id}`).get()).exists) return;
      if ((await deployModeOf(adminUid)) !== "hq") {
        console.error(`Déploiement d'un ticket ${id} : l'administrateur a quitté le mode hq, ${who.label} non déployé(s)`);
        await releaseReservation(adminUid, id);
        return;
      }
      const r = await requireRepo(adminUid, true);
      const out = await launchDeploy(adminUid, true, { asked: body.commit, version: null, supprimer: false, confirmes: null, r }, undefined, who, id);
      console.log(`Déploiement d'un ticket : ${out.id} (version ${out.numero}) lancé pour ${who.label}`);
    } catch (e: any) {
      const final = definitive(e) || lastAttempt;
      console.error(`Déploiement d'un ticket ${id} (${who.label}) ${final ? "abandonné" : "en erreur, nouvel essai"}`, e?.message ?? e);
      if (!final) throw e;
      await releaseReservation(adminUid, id);
    }
  },
);
