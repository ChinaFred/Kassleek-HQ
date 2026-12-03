import { onCall, HttpsError } from "firebase-functions/v2/https";
import { initializeApp } from "firebase-admin/app";

initializeApp();

export { addAccount, syncAccounts, equip } from "./sync";
export { deployStatus, deployAIs } from "./github";
export { gardenStatus, fightOpponents, startFights, refreshFights } from "./fights";

// Vérifie la chaîne app -> fonction -> droit admin.
export const ping = onCall((req) => {
  if (req.auth?.token.admin !== true) throw new HttpsError("permission-denied", "Réservé à l'administrateur.");
  return { ok: true };
});
export { explainStats, setClaudeKey } from "./claude";
