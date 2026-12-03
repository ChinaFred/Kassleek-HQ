import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { requireAdmin } from "./access";

/**
 * Invite (`on: true`) ou retire (`on: false`) un membre par son adresse Google. Un membre a son propre espace :
 * ses comptes Leek Wars, poireaux, combats, statistiques et sa clé Claude. Retirer un membre lui ferme l'accès
 * sans effacer ses données.
 */
export const setMember = onCall(async (req) => {
  const uid = requireAdmin(req);
  const email = String(req.data?.email ?? "").trim().toLowerCase();
  if (!/^[^\s@/]+@[^\s@/]+\.[a-z]{2,}$/.test(email) || email.length > 200) {
    throw new HttpsError("invalid-argument", "Adresse e-mail invalide.");
  }
  const ref = getFirestore().doc(`members/${email}`);
  if (req.data?.on === true) await ref.set({ email, invitedBy: uid, invitedAt: FieldValue.serverTimestamp() });
  else await ref.delete();
  return { ok: true };
});
