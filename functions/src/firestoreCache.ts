import { getFirestore } from "firebase-admin/firestore";

/**
 * Valeur gardée dans le document `path` pendant `ttlMs` (ou la durée `ttlMs` rendue par `load`, rangée avec la valeur), sinon
 * relue par `load`. `keep: false` (échec passager : GitHub injoignable…) : rien n'est écrit, et une valeur périmée déjà rangée
 * est rendue de préférence (journalisé). Sert la table de compatibilité du dépôt d'IA (1 h lue, 5 min absente ou en erreur)
 * et les libellés d'effets (24 h).
 */
export async function cached<T>(
  path: string, ttlMs: number, load: () => Promise<{ value: T; keep: boolean; ttlMs?: number }>,
): Promise<T> {
  const ref = getFirestore().doc(path);
  const snap = await ref.get();
  const at = snap.get("at");
  const ttl = snap.get("ttl");
  if (snap.exists && typeof at === "number" && Date.now() - at < (typeof ttl === "number" ? ttl : ttlMs)) return snap.get("value") as T;
  const r = await load();
  if (r.keep) {
    await ref.set({ value: r.value, at: Date.now(), ttl: r.ttlMs ?? ttlMs })
      .catch((e: any) => console.error(`Cache ${path} non écrit`, e?.message ?? e));
    return r.value;
  }
  if (snap.exists) {
    console.error(`Cache ${path} : relecture en échec, valeur rangée (at=${String(at)}) gardée`);
    return snap.get("value") as T;
  }
  return r.value;
}
