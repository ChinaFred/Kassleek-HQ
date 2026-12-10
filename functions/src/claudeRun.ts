import { randomUUID } from "node:crypto";
import { HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";

/**
 * Marqueur « appel à Claude en cours », un par utilisateur et par objet de l'appel (`users/{uid}/claudeRuns/{key}`, lu par
 * son propriétaire). Il est posé en transaction avant tout travail d'un callable facturé et levé à la fin, succès ou échec :
 * l'écran qui revient pendant l'appel désactive son bouton, et un second appel est refusé sans rien facturer. Sa durée de
 * vie (`until`, délai de la Function + MARGIN_S) libère l'objet si la Function meurt sans le lever. Le résultat payé est
 * rangé sans dépendre de lui : une erreur sur le marqueur après l'appel est journalisée, jamais renvoyée.
 *
 * Clés (reprises par l'app, `lib/core/appel_claude.dart`) : `advise-{leekId}`, `advice-{adviceId}`, `review-{leekId}`,
 * `stats-explain`, `stats-new` (premier appel d'un fil de questions, porte `threadId`), `stats-{threadId}`,
 * `speech-{leekId}-{tableau}`, `recommend-{leekId}`.
 */
export const MARGIN_S = 60;

export const runPath = (uid: string, key: string) => `users/${uid}/claudeRuns/${key}`;

/** Vrai si le marqueur `data` court encore à l'instant `now` (ms) ; absent, sans échéance ou échu : faux. */
export function runningNow(data: unknown, now: number): boolean {
  const until = (data as { until?: unknown } | null | undefined)?.until;
  return typeof until === "number" && until > now;
}

/**
 * Exécute `fn` sous le marqueur `key`. `timeoutSeconds` : délai de la Function appelante. `extra` : champs lus par l'écran
 * (ex. `threadId`). Refus si un marqueur court : `failed-precondition`, `details.reason: "running"`.
 */
export async function withClaudeRun<T>(
  uid: string, key: string, p: { label: string; timeoutSeconds: number; extra?: Record<string, unknown> }, fn: () => Promise<T>,
): Promise<T> {
  if (!/^[A-Za-z0-9_-]{1,120}$/.test(key)) throw new HttpsError("internal", `Clé de marqueur invalide : ${key}`);
  const db = getFirestore();
  const ref = db.doc(runPath(uid, key));
  const token = randomUUID();
  await db.runTransaction(async (t) => {
    const cur = (await t.get(ref)).data();
    if (runningNow(cur, Date.now())) {
      throw new HttpsError("failed-precondition", `Un appel à Claude est déjà en cours pour ${p.label} : attends sa réponse.`,
        { reason: "running" });
    }
    t.set(ref, {
      token, label: p.label, until: Date.now() + (p.timeoutSeconds + MARGIN_S) * 1000, startedAt: FieldValue.serverTimestamp(),
      ...(p.extra ?? {}),
    });
  });
  try {
    return await fn();
  } finally {
    // Seul le marqueur de cet appel est levé (un marqueur échu a pu être repris par un autre appel).
    await db.runTransaction(async (t) => {
      if ((await t.get(ref)).get("token") === token) t.delete(ref);
    }).catch((e: any) => console.error(`Marqueur ${key} non levé (échéance dans ${p.timeoutSeconds + MARGIN_S} s)`, e?.message ?? e));
  }
}
