import { onCall, HttpsError } from "firebase-functions/v2/https";
import { initializeApp } from "firebase-admin/app";

initializeApp();

// Vérifie que la chaîne app -> fonction -> droit admin fonctionne. À remplacer par les vraies fonctions
// (déclenchement des workflows GitHub, appels Claude) quand un jalon en a besoin.
export const ping = onCall((req) => {
  if (req.auth?.token.admin !== true) throw new HttpsError("permission-denied", "Réservé à l'administrateur.");
  return { ok: true };
});
