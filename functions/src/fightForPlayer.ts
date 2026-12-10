import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";
import { requireMember } from "./access";
import { lwGet } from "./leekwars";
import { loadRawFight } from "./rawStore";

/** Taille maximale du rapport rendu (JSON) : un combat de 4 contre 4 en fait moins de 200 Ko. */
const MAX_JSON = 4_000_000;

/**
 * Rapport brut d'un combat de l'appelant (réponse de `fight/get`), pour le lecteur officiel de Leek Wars (ADR-004).
 * Même contrôle que `analyzeFight` : membre, combat (ou combat de test) à lui, terminé. Rapport rangé (`fightRaw`), sinon le
 * `fight/get` public. Rien d'autre : ni journal d'IA, ni données du compte.
 */
export const fightForPlayer = onCall({ timeoutSeconds: 60 },async (req) => {
  const uid = await requireMember(req);
  const id = Number(req.data?.fightId);
  if (!Number.isInteger(id) || id <= 0) throw new HttpsError("invalid-argument", "Combat inconnu.");
  const test = req.data?.test === true;
  const d = await getFirestore().doc(`${test ? "testFights" : "fights"}/${id}`).get();
  if (!d.exists || d.get("ownerUid") !== uid) throw new HttpsError("not-found", "Combat inconnu.");
  if (d.get("status") !== "done") throw new HttpsError("failed-precondition", "Combat pas encore terminé.");

  let fight = await loadRawFight(id).catch((e: any) => {
    console.error(`Combat ${id} : rapport rangé illisible, lecture sur Leek Wars`, e?.message ?? e);
    return null;
  });
  if (!fight) {
    try {
      fight = await lwGet<any>(`fight/get/${id}`);
    } catch (e: any) {
      console.error(`Combat ${id} : fight/get public refusé`, e?.message ?? e);
      throw new HttpsError("unavailable", "Leek Wars ne rend pas ce combat : réessaie, ou ouvre-le sur Leek Wars.");
    }
  }
  if (!fight || typeof fight !== "object" || Number(fight.id) !== id || !fight.data) {
    console.error(`Combat ${id} : rapport sans déroulé (data)`);
    throw new HttpsError("unavailable", "Rapport du combat incomplet : ouvre-le sur Leek Wars.");
  }
  const size = Buffer.byteLength(JSON.stringify(fight), "utf8");
  if (size > MAX_JSON) {
    console.error(`Combat ${id} : rapport trop gros pour le lecteur (${size} octets)`);
    throw new HttpsError("resource-exhausted", "Rapport du combat trop gros pour le lecteur : ouvre-le sur Leek Wars.");
  }
  return { fight };
});
