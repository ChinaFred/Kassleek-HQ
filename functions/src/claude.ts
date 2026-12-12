import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import Anthropic from "@anthropic-ai/sdk";
import { ACCOUNTS_KEY, encrypt, decrypt } from "./crypto";
import { requireMember } from "./access";
import { STATS_SYSTEM, STATS_FORMAT, checkStatsInput, cleanConstats } from "./statsInsights";
import { withClaudeRun } from "./claudeRun";
import { PERIOD_RULE } from "./statsDays";

const MODEL = "claude-opus-5-5";
/** Plafond d'appels facturés par jour (UTC) et par utilisateur, tous écrans confondus. */
const DAILY_CAP = 100;

/**
 * Catalogue des postes de coût : chaque appel facturé porte l'un d'eux, rangé avec sa consommation et compté par
 * poste dans le compteur du jour (`usage/claude-{uid}-{jour}.byItem`).
 * - decryptage-stats : « Décrypter avec Claude » (écran Statistiques) ;
 * - recommandations : configuration et speechs (fonction `recommend`, sans point d'entrée dans l'app depuis J9) ;
 * - recommandations-poireau : bouton « Recommandations » de la fiche du poireau, premier appel d'un fil ;
 * - chat-poireau : question posée dans un fil de recommandations ;
 * - speechs-poireau : texte thématique de répliques (fiche du poireau › Répliques, J11) ;
 * - revue-combats : revue des 50 derniers combats d'une version (analyse des combats › « Revue par Claude », J12) ;
 * - revue-contradictoire : passe qui cherche à réfuter les failles de cette revue, juste après elle (une par revue avec failles) ;
 * - question-stats : question stratégique posée depuis l'écran Statistiques (`askStatsQuestion`).
 */
export const COST_ITEMS = [
  "decryptage-stats", "recommandations", "recommandations-poireau", "chat-poireau", "speechs-poireau", "revue-combats",
  "revue-contradictoire", "question-stats",
] as const;
export type CostItem = (typeof COST_ITEMS)[number];

let client: { key: string; api: Anthropic } | null = null;
const api = (key: string) => {
  if (client?.key !== key) client = { key, api: new Anthropic({ apiKey: key }) }; // une instance sert un utilisateur à la fois
  return client.api;
};

const aad = (uid: string) => `claude:${uid}`;

/**
 * Enregistre la clé API Claude de l'utilisateur : chaque utilisateur paie ses propres appels. La clé est vérifiée
 * (lecture gratuite du modèle), chiffrée dans `userSecrets/{uid}` (fermé à tout client) et n'est jamais renvoyée ;
 * `users/{uid}` ne garde que ses 4 derniers caractères. `key` vide : supprime la clé.
 */
export const setClaudeKey = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const key = String(req.data?.key ?? "").trim();
  const db = getFirestore();
  if (!key) {
    const batch = db.batch();
    batch.delete(db.doc(`userSecrets/${uid}`));
    batch.set(db.doc(`users/${uid}`), { claudeKeyHint: null, claudeKeyAt: FieldValue.serverTimestamp() }, { merge: true });
    await batch.commit();
    return { hint: null };
  }
  if (!/^sk-ant-[A-Za-z0-9_-]{20,200}$/.test(key)) throw new HttpsError("invalid-argument", "Ce n'est pas une clé API Claude (sk-ant-…).");
  // 10 essais par jour : la Function ne doit pas servir à tester des clés en masse.
  const tries = db.doc(`usage/setkey-${uid}-${new Date().toISOString().slice(0, 10)}`);
  await db.runTransaction(async (t) => {
    const n = ((await t.get(tries)).get("calls") as number | undefined) ?? 0;
    if (n >= 10) throw new HttpsError("resource-exhausted", "Trop d'essais de clé aujourd'hui.");
    t.set(tries, { calls: n + 1, uid }, { merge: true });
  });
  try {
    // Liste des modèles (gratuite) : valide toute clé active, quel que soit l'accès de l'organisation à MODEL.
    await new Anthropic({ apiKey: key, maxRetries: 0 }).models.list({ limit: 1 });
  } catch (e: any) {
    if (e instanceof Anthropic.AuthenticationError || e instanceof Anthropic.PermissionDeniedError) {
      throw new HttpsError("invalid-argument", "Clé refusée par l'API Claude : vérifie qu'elle est active dans la console.");
    }
    console.error("Vérification de clé Claude échouée", e?.status, e?.error?.type);
    throw new HttpsError("unavailable", `API Claude indisponible (${e?.status ?? "réseau"}).`);
  }
  const hint = `…${key.slice(-4)}`;
  const batch = db.batch();
  batch.set(db.doc(`userSecrets/${uid}`), { claudeKey: encrypt(key, aad(uid)), updatedAt: FieldValue.serverTimestamp() });
  batch.set(db.doc(`users/${uid}`), { claudeKeyHint: hint, claudeKeyAt: FieldValue.serverTimestamp() }, { merge: true });
  await batch.commit();
  return { hint };
});

const NO_KEY = "Aucune clé Claude : ajoute la tienne (menu ⋮ › Ma clé API Claude).";
const CAP_REACHED = `Plafond de ${DAILY_CAP} appels à Claude par jour atteint.`;
const today = () => new Date().toISOString().slice(0, 10);
const counterRef = (uid: string, day: string) => getFirestore().doc(`usage/claude-${uid}-${day}`);

/**
 * Vérifie, sans rien compter, qu'un appel de `uid` passerait : clé enregistrée et plafond du jour pas atteint. À faire
 * avant des lectures coûteuses ; `callClaude` refait les deux vérifications (le plafond en transaction, avec l'incrément).
 */
export async function checkClaudeReady(uid: string): Promise<void> {
  const db = getFirestore();
  const [secret, counter] = await Promise.all([db.doc(`userSecrets/${uid}`).get(), counterRef(uid, today()).get()]);
  if (!secret.get("claudeKey")) throw new HttpsError("failed-precondition", NO_KEY);
  if (((counter.get("calls") as number | undefined) ?? 0) >= DAILY_CAP) throw new HttpsError("resource-exhausted", CAP_REACHED);
}

export const usageOf = (msg: Anthropic.Beta.BetaMessage) => ({
  input: msg.usage.input_tokens, output: msg.usage.output_tokens,
  cacheRead: msg.usage.cache_read_input_tokens ?? 0, cacheWrite: msg.usage.cache_creation_input_tokens ?? 0,
});

/**
 * Un appel facturé à Claude avec la clé de `uid` : vérifie la clé, compte l'appel dans le plafond journalier de
 * l'utilisateur (avant l'appel), traduit les erreurs et le refus, puis ajoute les jetons consommés au compteur du jour.
 * `context` : données figées placées après le système et mises en cache (même préfixe à chaque question d'un fil).
 * `messages` : conversation complète ; sinon `content` forme un seul message.
 * Le compteur du jour est aussi recopié dans `users/{uid}.claudeUsage`, que l'app lit pour l'annoncer avant un appel.
 */
export async function callClaude(
  uid: string,
  p: {
    costItem: CostItem; system: string; context?: string; content?: string; messages?: Anthropic.Beta.BetaMessageParam[];
    format?: Record<string, unknown>; effort?: "low" | "medium" | "high"; maxTokens?: number;
    /** Durée du cache du bloc `context` : 5 min par défaut, 1 h pour un fil où les questions s'espacent (écriture plus chère). */
    cacheTtl?: "5m" | "1h";
    /**
     * Délai de l'appel (ms) et relances, pour un appelant qui doit finir avant le délai de sa Function. Absents : réglages du
     * client par défaut (10 min, 2 relances), inchangés pour les autres appelants.
     */
    timeoutMs?: number; maxRetries?: number;
  },
): Promise<Anthropic.Beta.BetaMessage> {
  if (!COST_ITEMS.includes(p.costItem)) throw new HttpsError("internal", `Poste de coût inconnu : ${p.costItem}`);
  const messages = p.messages ?? (p.content ? [{ role: "user" as const, content: p.content }] : []);
  if (!messages.length) throw new HttpsError("internal", "Aucun message pour Claude.");
  const db = getFirestore();
  const secret = (await db.doc(`userSecrets/${uid}`).get()).get("claudeKey") as string | undefined;
  if (!secret) throw new HttpsError("failed-precondition", NO_KEY);
  const key = decrypt(secret, aad(uid));

  const day = today();
  const counter = counterRef(uid, day);
  await db.runTransaction(async (t) => {
    const n = ((await t.get(counter)).get("calls") as number | undefined) ?? 0;
    if (n >= DAILY_CAP) throw new HttpsError("resource-exhausted", CAP_REACHED);
    t.set(counter, { calls: n + 1, day, uid, byItem: { [p.costItem]: FieldValue.increment(1) } }, { merge: true });
    t.set(db.doc(`users/${uid}`), { claudeUsage: { day, calls: n + 1, cap: DAILY_CAP } }, { merge: true });
  });

  let msg: Anthropic.Beta.BetaMessage;
  try {
    msg = await api(key).beta.messages.create({
      model: MODEL,
      max_tokens: p.maxTokens ?? 16000,
      output_config: { effort: p.effort ?? "medium", ...(p.format ? { format: { type: "json_schema", schema: p.format } } : {}) },
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default",
      system: p.context
        ? [{ type: "text", text: p.system }, {
          type: "text", text: p.context, cache_control: { type: "ephemeral", ...(p.cacheTtl ? { ttl: p.cacheTtl } : {}) },
        }]
        : p.system,
      messages,
    }, {
      ...(p.timeoutMs !== undefined ? { timeout: Math.max(1000, Math.floor(p.timeoutMs)) } : {}),
      ...(p.maxRetries !== undefined ? { maxRetries: p.maxRetries } : {}),
    });
  } catch (e: any) {
    console.error("Appel Claude échoué", e?.status, e?.error?.type);
    if (p.timeoutMs !== undefined && e instanceof Anthropic.APIConnectionTimeoutError) throw new HttpsError("deadline-exceeded", "API Claude trop lente : délai dépassé.");
    if (e instanceof Anthropic.AuthenticationError) throw new HttpsError("failed-precondition", "Ta clé Claude est refusée : remplace-la (menu ⋮ › Ma clé API Claude).");
    if (e instanceof Anthropic.RateLimitError) throw new HttpsError("resource-exhausted", "API Claude saturée : réessaie plus tard.");
    throw new HttpsError("unavailable", `API Claude indisponible (${e?.status ?? "réseau"}).`);
  }
  if (msg.stop_reason === "refusal") throw new HttpsError("failed-precondition", "Claude a refusé cette demande.");
  const u = usageOf(msg);
  await counter.set({
    inputTokens: FieldValue.increment(u.input), outputTokens: FieldValue.increment(u.output),
    cacheReadTokens: FieldValue.increment(u.cacheRead), cacheWriteTokens: FieldValue.increment(u.cacheWrite),
  }, { merge: true });
  return msg;
}

const EXPLAIN_TIMEOUT_S = 300;

/**
 * Décryptage des statistiques par Claude, avec la clé de l'utilisateur qui clique. Un appel par clic (jamais
 * automatique), plafonné à DAILY_CAP par jour et par utilisateur.
 * Entrée : `{scope, filtres: {type, periode}, series}`, résumé des cartes calculé par l'écran Statistiques
 * (`resumePourClaude`), vérifié par `checkStatsInput`. Sortie structurée : 3 constats au plus, rangés dans `analyses`
 * avec leurs filtres, leur poste de coût et leur consommation, pour être relus sans nouvel appel.
 */
export const explainStats = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: EXPLAIN_TIMEOUT_S }, async (req) => {
  const uid = await requireMember(req);
  const checked = checkStatsInput(req.data);
  if (!checked.ok) throw new HttpsError("invalid-argument", checked.error);
  const { scope, filters, input } = checked;
  // Un décryptage à la fois par utilisateur (marqueur `stats-explain`, voir claudeRun.ts).
  const run = { label: `le décryptage de « ${scope} »`, timeoutSeconds: EXPLAIN_TIMEOUT_S };
  return withClaudeRun(uid, "stats-explain", run, async () => {
    const msg = await callClaude(uid, {
      costItem: "decryptage-stats",
      system: STATS_SYSTEM,
      content: `Périmètre : ${scope} · combats ${filters.type} · période : ${filters.periode}${filters.periode === "tout" ? "" : ` (${PERIOD_RULE})`}\n\nRésumé des cartes (JSON) :\n${input}`,
      format: STATS_FORMAT,
      maxTokens: 8000,
    });
    const text = msg.content.flatMap((b) => (b.type === "text" ? [b.text] : [])).join("");
    let out: unknown;
    try {
      out = JSON.parse(text);
    } catch (e) {
      console.error("Décryptage illisible", msg.stop_reason, text.length, String((e as any)?.message ?? e).slice(0, 80));
      throw new HttpsError("internal", msg.stop_reason === "max_tokens" ? "Décryptage tronqué : réessaie." : "Réponse de Claude illisible.");
    }
    const constats = cleanConstats(out);
    const ref = await getFirestore().collection("analyses").add({
      kind: "stats", scope, filters, constats, model: msg.model,
      costItem: "decryptage-stats", usage: usageOf(msg), createdAt: FieldValue.serverTimestamp(), ownerUid: uid,
    });
    return { id: ref.id, constats };
  });
});
