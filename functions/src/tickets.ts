import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { requireMember } from "./access";
import { ACCOUNTS_KEY } from "./crypto";
import { gh, requireRepo, LEEKWARS_GITHUB_TOKEN } from "./github";
import { AUTOMATIC_BLOCK_REFUSAL, automaticBlockIn, safeIssueText } from "./issueText";

/**
 * Suivi des tickets ouverts depuis HQ (`aiRequests`) dans le dépôt d'IA de l'éleveur.
 * - Profil et répliques (`auto` vrai) : le ticket porte un bloc ```kassleek que le workflow « Ticket automatique » du
 *   dépôt d'IA applique, teste, commite et déploie, puis il commente (« Appliqué : … » ou « Non appliqué : … ») et ferme le ticket,
 *   ou pose l'étiquette `automatique-en-echec`. Contrat : `scripts/tickets/ticket.mjs` du dépôt d'IA.
 * - Autres tickets (revue des combats) : la session du dépôt d'IA commente une proposition de traitement ; l'éleveur la valide
 *   (étiquette `traitement-valide`) ou la refuse (commentaire et fermeture) dans HQ.
 * Fonctions pures `kassleekBlock` et `ticketState` testées par `test/tickets.test.js`.
 */

export const VALIDATED = "traitement-valide";
export const AUTO_FAILED = "automatique-en-echec";
const BOT = "github-actions[bot]";
const MAX_SYNC = 30;
const SYNC_EVERY_MS = 30_000;
const MAX_TEXT = 6000;
/** Début du commentaire de refus écrit par HQ : il n'est pas pris pour une proposition. */
const REFUSAL = "Refusé par l'éleveur dans Kass'leek HQ";
const VALIDATION = "Traitement validé par l'éleveur dans Kass'leek HQ";

/** Bloc ```kassleek lu par le workflow « Ticket automatique » (JSON sur une ligne, jamais passé par `safeIssueText`). */
export function kassleekBlock(change: Record<string, unknown>): string {
  return "\n## Changement automatique\n\nAppliqué, testé et déployé par le workflow « Ticket automatique » du dépôt d'IA.\n\n" +
    "```kassleek\n" + JSON.stringify(change) + "\n```\n";
}

type Comment = { user?: { login?: string } | null; author_association?: string; body?: string | null; html_url?: string; created_at?: string };
/** Auteurs dont un commentaire peut être une proposition : un inconnu peut commenter un dépôt public. */
const TRUSTED = ["OWNER", "MEMBER", "COLLABORATOR"];
type Issue = { state?: string; state_reason?: string | null; labels?: ({ name?: string } | string)[] };

export type TicketState = {
  status: "en-cours" | "applique" | "echec" | "attente" | "propose" | "valide" | "refuse" | "traite" | "ferme";
  labels: string[];
  bot: { body: string; url: string | null; at: string | null; commit: string | null } | null;
  proposal: { author: string; body: string; url: string | null; at: string | null } | null;
};

const cut = (t: unknown) => String(t ?? "").slice(0, MAX_TEXT);

/** État d'un ticket d'après l'issue GitHub et ses commentaires (dans l'ordre de GitHub, du plus ancien au plus récent). */
export function ticketState(auto: boolean, issue: Issue, comments: Comment[]): TicketState {
  const labels = (issue.labels ?? []).map((l) => (typeof l === "string" ? l : String(l?.name ?? ""))).filter(Boolean);
  const closed = issue.state === "closed";
  // Réponse du dépôt d'IA : dernier commentaire du workflow, ou de l'éleveur ou d'un collaborateur sur un ticket automatique
  // (correction à la main d'une réponse fausse du workflow).
  const answer = [...comments].reverse().find((c) => c.user?.login === BOT || (auto && TRUSTED.includes(String(c.author_association)))) ?? null;
  const bot = answer ? {
    body: cut(answer.body), url: answer.html_url ?? null, at: answer.created_at ?? null,
    commit: /Commit ([0-9a-f]{7,40})|commit ([0-9a-f]{7,40})/.exec(String(answer.body ?? ""))?.slice(1).find(Boolean) ?? null,
  } : null;
  if (auto) {
    const status = labels.includes(AUTO_FAILED) ? "echec"
      : closed && (issue.state_reason === "completed" || bot?.body.startsWith("Appliqué")) ? "applique"
      : closed ? "ferme" : "en-cours";
    return { status, labels, bot, proposal: null };
  }
  const last = [...comments].reverse()
    .find((c) => c.user?.login !== BOT && TRUSTED.includes(String(c.author_association)) && ![REFUSAL, VALIDATION].some((m) => String(c.body ?? "").startsWith(m)) && String(c.body ?? "").trim()) ?? null;
  const proposal = last ? { author: String(last.user?.login ?? "?"), body: cut(last.body), url: last.html_url ?? null, at: last.created_at ?? null } : null;
  const status = closed ? (issue.state_reason === "not_planned" ? "refuse" : "traite")
    : labels.includes(VALIDATED) ? "valide"
    : proposal ? "propose" : "attente";
  return { status, labels, bot, proposal };
}

const FINAL = ["applique", "refuse", "traite", "ferme"];

/**
 * Relit sur GitHub les tickets encore ouverts de l'appelant (30 plus récents) et range leur état dans `aiRequests`.
 * Appelé à l'ouverture de la liste des tickets ; une fois par 30 s au plus par utilisateur.
 */
export const syncTickets = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const db = getFirestore();
  const mark = db.doc(`usage/tickets-sync-${uid}`);
  const fresh = await db.runTransaction(async (t) => {
    const at = Number((await t.get(mark)).get("at") ?? 0);
    if (Date.now() - at < SYNC_EVERY_MS) return false;
    t.set(mark, { at: Date.now(), uid });
    return true;
  });
  if (!fresh) return { synced: 0, skipped: true };
  const repo = await requireRepo(uid, req.auth?.token.admin === true);
  const docs = (await db.collection("aiRequests").where("ownerUid", "==", uid).get()).docs
    .filter((d) => d.get("repo") === repo.name && Number.isInteger(d.get("issueNumber")) && !FINAL.includes(d.get("status")))
    .sort((a, b) => (b.get("createdAt")?.toMillis?.() ?? 0) - (a.get("createdAt")?.toMillis?.() ?? 0))
    .slice(0, MAX_SYNC);
  let synced = 0;
  for (const d of docs) {
    const n = d.get("issueNumber");
    try {
      const [issue, comments] = await Promise.all([
        gh<Issue>(repo, `/issues/${n}`),
        gh<Comment[]>(repo, `/issues/${n}/comments?per_page=100`),
      ]);
      await d.ref.update({ ...ticketState(d.get("auto") === true, issue, comments ?? []), syncedAt: FieldValue.serverTimestamp() });
      synced++;
    } catch (e: any) {
      console.error(`Ticket ${repo.name}#${n} illisible`, e?.message ?? e);
    }
  }
  return { synced, skipped: false };
});

/**
 * Décision de l'éleveur sur la proposition de traitement d'un ticket non automatique : `valider` pose l'étiquette
 * `traitement-valide` (la session du dépôt d'IA implémente ensuite) ; `refuser` commente la raison et ferme le ticket.
 * Entrée : `{id, action: "valider" | "refuser", reason?}`.
 */
export const decideTicket = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const action = req.data?.action;
  if (!["valider", "refuser"].includes(action)) throw new HttpsError("invalid-argument", "Décision invalide.");
  const db = getFirestore();
  const ref = db.doc(`aiRequests/${String(req.data?.id ?? "").replace(/\//g, "")}`);
  const doc = await ref.get();
  if (!doc.exists || doc.get("ownerUid") !== uid) throw new HttpsError("not-found", "Ticket inconnu.");
  if (doc.get("auto") === true) throw new HttpsError("failed-precondition", "Ce ticket est traité automatiquement.");
  if (FINAL.includes(doc.get("status"))) throw new HttpsError("failed-precondition", "Ce ticket est déjà fermé.");
  const repo = await requireRepo(uid, req.auth?.token.admin === true);
  if (doc.get("repo") !== repo.name) throw new HttpsError("failed-precondition", `Ce ticket est dans ${doc.get("repo")}, pas dans ton dépôt actuel.`);
  const n = doc.get("issueNumber");
  if (action === "valider") {
    // La proposition validée est celle que l'app affichait : elle est citée dans le ticket, un commentaire arrivé ensuite n'est pas validé.
    const url = doc.get("proposal.url");
    if (typeof url !== "string") throw new HttpsError("failed-precondition", "Pas encore de proposition à valider.");
    await gh(repo, `/issues/${n}/comments`, {
      method: "POST", body: JSON.stringify({ body: `${VALIDATION} : ${url}` }),
    });
    await gh(repo, `/issues/${n}/labels`, { method: "POST", body: JSON.stringify({ labels: [VALIDATED] }) });
    await ref.update({ status: "valide", decision: { action, proposalUrl: url, at: FieldValue.serverTimestamp() } });
  } else {
    // Raison écrite dans l'app : rendue inoffensive (aucune notification, balise ni renvoi croisé, issueText.ts). Un commentaire
    // n'est jamais lu comme ticket automatique (le workflow ne lit que le corps du ticket), la garde est la même par prudence.
    const reason = safeIssueText(String(req.data?.reason ?? "").trim().slice(0, 1000));
    if (automaticBlockIn(reason)) throw new HttpsError("invalid-argument", AUTOMATIC_BLOCK_REFUSAL);
    await gh(repo, `/issues/${n}/comments`, {
      method: "POST", body: JSON.stringify({ body: `${REFUSAL}.${reason ? `\n\n${reason}` : ""}` }),
    });
    await gh(repo, `/issues/${n}`, { method: "PATCH", body: JSON.stringify({ state: "closed", state_reason: "not_planned" }) });
    await ref.update({ status: "refuse", decision: { action, reason, at: FieldValue.serverTimestamp() } });
  }
  return { status: action === "valider" ? "valide" : "refuse" };
});
