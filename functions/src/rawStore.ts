import { gzipSync, gunzipSync } from "node:zlib";
import { getFirestore, FieldValue } from "firebase-admin/firestore";

/**
 * Combats complets rangés tels que Leek Wars les rend (remplace l'archive Git `LWGarden/Data/fights`) :
 * - `fightRaw/{id}` : `fight/get` compressé (gzip), date, type, contexte, fermiers dont un journal est rangé ;
 * - `fightRaw/{id}/logs/{farmerId}` : `fight/get-logs` vu par ce fermier, compressé (un document par fermier : un journal
 *   fait jusqu'à 700 Ko, 60 Ko compressé).
 * Un combat de test (`testFights.ts`) y est rangé aussi, marqué `test: true` avec `testInfo` (propriétaire, fermier, série, version
 * d'IA) : il n'a pas de résumé dans `fights`, l'export lit ces champs à sa place.
 * Aucun accès client (règles Firestore : refus par défaut) ; lus par l'export (`exportFights`) et les analyses.
 */

/** Marque d'un combat de test dans `fightRaw` : ce que `fights/{id}` porte pour un combat classé. */
export type TestMark = { ownerUid: string; farmerId: number; seriesId: string | null; aiVersion: unknown };

/** Taille maximale d'un champ compressé : la limite d'un document Firestore est 1 Mio. */
const MAX_BYTES = 900_000;

export const pack = (value: unknown): Buffer => gzipSync(Buffer.from(JSON.stringify(value), "utf8"));
export const unpack = <T = any>(bytes: Buffer | Uint8Array): T => JSON.parse(gunzipSync(Buffer.from(bytes)).toString("utf8"));

/** Range le détail d'un combat (`test` : combat de test, marqué). Rend false (journalisé) s'il est trop gros. */
export async function saveFightRaw(fight: any, source: string, test?: TestMark): Promise<boolean> {
  const bytes = pack(fight);
  if (bytes.length > MAX_BYTES) {
    console.error(`Combat ${fight?.id} : détail trop gros (${bytes.length} octets compressés), non rangé`);
    return false;
  }
  await getFirestore().doc(`fightRaw/${fight.id}`).set({
    id: fight.id, date: fight.date ?? null, type: fight.type ?? null, context: fight.context ?? null,
    fight: bytes, size: bytes.length, source, savedAt: FieldValue.serverTimestamp(),
    ...(test ? { test: true, testInfo: test } : {}),
  }, { merge: true });
  return true;
}

/** Range le journal de l'IA d'un combat vu par un fermier, et le note dans le document du combat. */
export async function saveLogsRaw(fightId: number, farmerId: number, logs: unknown, source: string): Promise<boolean> {
  const bytes = pack(logs);
  if (bytes.length > MAX_BYTES) {
    console.error(`Combat ${fightId} : journal du fermier ${farmerId} trop gros (${bytes.length} octets compressés), non rangé`);
    return false;
  }
  const ref = getFirestore().doc(`fightRaw/${fightId}`);
  await ref.collection("logs").doc(String(farmerId)).set({
    farmerId, logs: bytes, size: bytes.length, source, savedAt: FieldValue.serverTimestamp(),
  });
  await ref.set({ logsFarmers: FieldValue.arrayUnion(farmerId) }, { merge: true });
  return true;
}

/**
 * Range le détail et le journal d'un combat de test dans `fightRaw`, marqués comme test, pour l'export. Rend l'état écrit dans
 * `testFights/{id}.raw` : « ok », « sans-journal » (détail seul) ou null (rien rangé). Ne lève jamais : la série continue.
 */
export async function saveTestRaw(fight: any, logs: unknown, mark: TestMark, source: string): Promise<"ok" | "sans-journal" | null> {
  try {
    if (!(await saveFightRaw(fight, source, mark))) return null;
    return logs && (await saveLogsRaw(Number(fight.id), mark.farmerId, logs, source)) ? "ok" : "sans-journal";
  } catch (e: any) {
    console.error(`Combat de test ${fight?.id} : détail non rangé pour l'export`, e?.message ?? e);
    return null;
  }
}

/** Détail rangé d'un combat (`fight/get`), sans ses journaux, ou null s'il n'est pas rangé. */
export async function loadRawFight(fightId: number): Promise<any | null> {
  const doc = await getFirestore().doc(`fightRaw/${fightId}`).get();
  const bytes = doc.exists ? doc.get("fight") : null;
  return bytes ? unpack(bytes) : null;
}

/** Détail et journaux rangés d'un combat, ou null s'il n'est pas rangé. */
export async function loadRaw(fightId: number) {
  const ref = getFirestore().doc(`fightRaw/${fightId}`);
  const [doc, logs] = await Promise.all([ref.get(), ref.collection("logs").get()]);
  if (!doc.exists) return null;
  return {
    // Détail absent : document qui ne porte que l'état du journal (détail refusé par Leek Wars, voir `archive.ts`).
    fight: doc.get("fight") ? unpack(doc.get("fight")) : null,
    logs: Object.fromEntries(logs.docs.map((d) => [d.id, unpack(d.get("logs"))])),
    savedAt: doc.get("savedAt")?.toDate?.()?.toISOString?.() ?? null,
    test: doc.get("test") === true,
    testInfo: (doc.get("testInfo") ?? null) as TestMark | null,
  };
}
