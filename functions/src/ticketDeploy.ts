import { createHash, timingSafeEqual } from "node:crypto";
import { onRequest, HttpsError } from "firebase-functions/v2/https";
import { defineSecret } from "firebase-functions/params";
import { getFirestore } from "firebase-admin/firestore";
import { ACCOUNTS_KEY } from "./crypto";
import { LEEKWARS_GITHUB_TOKEN } from "./github";
import { deployModeOf, launchDeploy, startGate } from "./hqDeployRun";

/**
 * Déploiement d'un ticket automatique par HQ (ADR-003). Le workflow « Ticket automatique » du dépôt d'IA de l'administrateur
 * (`scripts/tickets/traiter.mjs`), après avoir poussé ses tickets appliqués, appelle `POST /api/ticket-deploy` (réécriture
 * Hosting) avec `Authorization: Bearer <TICKET_DEPLOY_TOKEN>` et `{commit: sha 40, tickets: [numéros]}` :
 * - `200 {mode: "workflow"}` : l'administrateur n'est pas en mode `hq` (`config/admin` -> `users/{uid}.deployMode`), le
 *   workflow lance lui-même `deploy-leek.yml` ;
 * - `200 {mode: "hq", deploymentId, numero}` : déploiement HQ mis en file sur tous ses comptes, `origin: "ticket"`, sans corbeille ;
 * - `409 {error}` : un déploiement est déjà en cours ; `422 {error, enCours?}` : commit refusé (hors branche par défaut,
 *   checks pas verts ; `enCours: true` et « en cours » dans `error` si les checks tournent encore, à réessayer) ;
 * - `429 {error}` : plafond journalier ; `400` : entrée invalide ; `401` : jeton refusé ; `405` : autre méthode.
 * Jeton fixe distinct de `EXPORT_TOKEN` (un jeton de lecture ne déploie pas), créé par le workflow de déploiement de HQ,
 * jamais journalisé. Mêmes garde-fous que `startDeploy` (plafond, verrou, checks verts exigés même pour un commit déjà publié).
 */
export const TICKET_DEPLOY_TOKEN = defineSecret("TICKET_DEPLOY_TOKEN");

const SHA40 = /^[0-9a-f]{40}$/;
const MAX_TICKETS = 50;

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

/** Code HTTP d'un refus de `startGate`/`launchDeploy` (`details.raison`) ; null : erreur interne (500). */
export function statusOf(e: unknown): number | null {
  if (!(e instanceof HttpsError)) return null;
  switch ((e.details as any)?.raison) {
    case "verrou": return 409;
    case "plafond": return 429;
    case "commit": case "controles": case "controles_en_cours": return 422;
    default: return null;
  }
}

export const ticketDeploy = onRequest(
  {
    secrets: [TICKET_DEPLOY_TOKEN, LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], invoker: "public", maxInstances: 1, concurrency: 1,
    timeoutSeconds: 300, memory: "512MiB",
  },
  async (req, res) => {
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
    const body = req.is("application/json") ? parseTicketBody(req.body) : null;
    if (!body) {
      res.status(400).json({ error: "Corps attendu : {commit: sha de 40 caractères, tickets: [numéros]}" });
      return;
    }
    try {
      const adminUid = (await getFirestore().doc("config/admin").get()).get("uid");
      if (typeof adminUid !== "string") {
        console.error("Déploiement d'un ticket : administrateur inconnu (config/admin)");
        res.status(503).json({ error: "Administrateur inconnu" });
        return;
      }
      if ((await deployModeOf(adminUid)) !== "hq") {
        res.status(200).json({ mode: "workflow" });
        return;
      }
      const asked = await startGate(adminUid, true, { commit: body.commit, supprimer: false });
      const label = `ticket${body.tickets.length > 1 ? "s" : ""} ${body.tickets.map((t) => `#${t}`).join(", ")}`;
      const out = await launchDeploy(adminUid, true, asked, undefined, {
        origin: "ticket", auteur: `Ticket automatique (${label})`.slice(0, 200), tickets: body.tickets, strict: true,
      });
      console.log(`Déploiement d'un ticket : ${out.id} (version ${out.numero}) pour ${label}`);
      res.status(200).json({ mode: "hq", deploymentId: out.id, numero: out.numero });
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
