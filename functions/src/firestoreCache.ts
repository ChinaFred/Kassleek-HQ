import { getFirestore } from "firebase-admin/firestore";

/**
 * Valeur gardée dans le document `path` pendant `ttlMs`, sinon relue par `load`. `keep: false` (échec passager : GitHub
 * injoignable…) : rien n'est écrit, et une valeur périmée déjà rangée est rendue de préférence (journalisé). Sert la table de
 * compatibilité du dépôt d'IA (1 h) et les libellés d'effets (24 h).
 */
export async function cached<T>(path: string, ttlMs: number, load: () => Promise<{ value: T; keep: boolean }>): Promise<T> {
  const ref = getFirestore().doc(path);
  const snap = await ref.get();
  const at = snap.get("at");
  if (snap.exists && typeof at === "number" && Date.now() - at < ttlMs) return snap.get("value") as T;
  const r = await load();
  if (r.keep) {
    await ref.set({ value: r.value, at: Date.now() }).catch((e: any) => console.error(`Cache ${path} non écrit`, e?.message ?? e));
    return r.value;
  }
  if (snap.exists) {
    console.error(`Cache ${path} : relecture en échec, valeur rangée (at=${String(at)}) gardée`);
    return snap.get("value") as T;
  }
  return r.value;
}
