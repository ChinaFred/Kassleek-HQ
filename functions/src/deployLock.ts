import { getFirestore } from "firebase-admin/firestore";

/**
 * Verrou d'écriture d'un compte pendant le déploiement par HQ (`usage/deployAccount-{farmerId}`, écrit par `hqDeployRun.ts`) :
 * tant qu'il court, HQ ne lance aucun combat sur ce compte, qui jouerait un code à moitié écrit.
 */
export const accountLockPath = (farmerId: number) => `usage/deployAccount-${farmerId}`;

/** Message de refus si le compte est en cours d'écriture, sinon null. */
export async function deployingMessage(farmerId: number): Promise<string | null> {
  const lock = await getFirestore().doc(accountLockPath(farmerId)).get();
  if (Number(lock.get("until") ?? 0) <= Date.now()) return null;
  return "HQ écrit les IA de ce compte (déploiement en cours) : relance le combat une fois ce compte déployé.";
}
