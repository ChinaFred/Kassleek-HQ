import { HttpsError, CallableRequest } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";

/** Administrateur (claim `admin`) : gère les membres et redéploie les IA. */
export function requireAdmin(req: CallableRequest): string {
  if (req.auth?.token.admin !== true) throw new HttpsError("permission-denied", "Réservé à l'administrateur.");
  return req.auth.uid;
}

/**
 * Membre : l'administrateur, ou un compte Google dont l'adresse vérifiée figure dans `members`.
 * Rend l'uid, propriétaire des données que l'appel lit ou écrit.
 */
export async function requireMember(req: CallableRequest): Promise<string> {
  const auth = req.auth;
  if (!auth) throw new HttpsError("unauthenticated", "Connexion requise.");
  if (auth.token.admin === true) return auth.uid;
  const email = auth.token.email_verified === true ? String(auth.token.email ?? "").toLowerCase() : "";
  if (email && (await getFirestore().doc(`members/${email}`).get()).exists) return auth.uid;
  throw new HttpsError("permission-denied", "Accès non autorisé : demande à l'administrateur de t'inviter.");
}

/** Lit un document et vérifie qu'il appartient à `uid`. Inconnu et étranger donnent le même message. */
export async function ownedDoc(path: string, uid: string, missing: string) {
  const data = (await getFirestore().doc(path).get()).data();
  if (!data || data.ownerUid !== uid) throw new HttpsError("not-found", missing);
  return data;
}
