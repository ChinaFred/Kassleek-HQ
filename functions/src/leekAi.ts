import { onCall, HttpsError } from "firebase-functions/v2/https";
import { requireMember, ownedDoc } from "./access";
import { ACCOUNTS_KEY } from "./crypto";
import { deployingMessage } from "./deployLock";
import { quota } from "./github";
import { isReleaseFile, normalizeAiPath, remoteTree } from "./hqDeploy";
import { lwGet } from "./leekwars";
import { CredentialsRefused, lwAuth, LwError, NoCredentials } from "./session";

/**
 * Affectation manuelle de l'IA d'un poireau (ADR-003, étape 4), indépendante du déploiement : un déploiement ne change
 * aucune affectation. Services de Leek Wars (liste `service/get-all`, vérifiée le 2026-12-11) : `ai/get-farmer-tree`
 * (IA du compte, et `leek_ais` : poireau -> chemin de son IA) et `POST leek/set-ai {leek_id, ai_path}`.
 */

const READS_PER_DAY = 200;
const CHANGES_PER_DAY = 50;

/** Chemin de l'IA d'un poireau dans une réponse de Leek Wars (`ai` objet ou chaîne), null sans IA. */
const aiPathOf = (ai: any): string | null => {
  const p = typeof ai === "string" ? ai : (ai?.path ?? ai?.file_path ?? null);
  return typeof p === "string" && p.trim() ? p : null;
};

/**
 * IA proposées pour un poireau : fichiers de l'arbre du compte, sans le fichier de version (`DEPLOYED.ts`), triés.
 * Fonction pure, testée.
 */
export function aiChoices(files: string[]): string[] {
  return [...new Set(files.filter((f) => !isReleaseFile(f)))].sort((a, b) => a.localeCompare(b, "fr"));
}

/** Arbre des IA du compte et IA actuelle du poireau (`leek_ais`, sinon l'API publique `leek/get`). */
async function treeAndCurrent(farmerId: number, leekId: number) {
  const raw = await lwAuth<any>(farmerId, "GET", "ai/get-farmer-tree");
  const files = aiChoices(remoteTree(raw).files);
  const fromTree = raw?.leek_ais && typeof raw.leek_ais === "object" ? raw.leek_ais[String(leekId)] : undefined;
  let current: string | null;
  if (fromTree !== undefined) {
    current = aiPathOf(fromTree);
  } else {
    const r = await lwGet<any>(`leek/get/${leekId}`);
    current = aiPathOf(r?.ai ?? r?.leek?.ai);
  }
  return { files, current };
}

function lwHttpsError(e: any): HttpsError {
  if (e instanceof HttpsError) return e;
  if (e instanceof LwError) return new HttpsError("failed-precondition", `Leek Wars refuse : ${e.code}`, { reason: "leekwars", code: e.code });
  if (e instanceof NoCredentials || e instanceof CredentialsRefused) return new HttpsError("failed-precondition", e.message);
  console.error("Affectation d'IA : erreur inattendue", e);
  return new HttpsError("unavailable", "Leek Wars ne répond pas : réessaie dans un instant.");
}

async function ownedLeek(uid: string, raw: unknown) {
  const leekId = Number(raw);
  if (!Number.isInteger(leekId) || leekId <= 0) throw new HttpsError("invalid-argument", "Poireau invalide.");
  const leek = await ownedDoc(`leeks/${leekId}`, uid, "Poireau inconnu : lance une synchro.");
  return { leekId, farmerId: Number(leek.farmerId), name: String(leek.name ?? leekId) };
}

/** `{leekId}` → `{current: chemin | null, ais: [chemins]}` : IA actuelle du poireau et IA du compte. */
export const leekAiChoices = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const { leekId, farmerId } = await ownedLeek(uid, req.data?.leekId);
  await quota(uid, "leekaiRead", READS_PER_DAY, `Plafond de ${READS_PER_DAY} lectures des IA par jour atteint.`);
  try {
    const { files, current } = await treeAndCurrent(farmerId, leekId);
    return { current, ais: files };
  } catch (e) {
    throw lwHttpsError(e);
  }
});

/**
 * `{leekId, aiPath}` → `{ok, current}` : donne au poireau une IA de son compte. Refusé pendant un déploiement de ce compte
 * (l'IA choisie pourrait être en cours d'écriture) et pour un chemin absent de l'arbre du compte, relu juste avant.
 */
export const setLeekAi = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const { leekId, farmerId, name } = await ownedLeek(uid, req.data?.leekId);
  let asked: string;
  try {
    asked = normalizeAiPath(req.data?.aiPath);
  } catch {
    throw new HttpsError("invalid-argument", "Chemin d'IA invalide.");
  }
  const busy = await deployingMessage(farmerId);
  if (busy) throw new HttpsError("failed-precondition", "HQ écrit les IA de ce compte (déploiement en cours) : réessaie une fois le compte déployé.");
  await quota(uid, "leekaiSet", CHANGES_PER_DAY, `Plafond de ${CHANGES_PER_DAY} changements d'IA par jour atteint.`);
  try {
    const { files } = await treeAndCurrent(farmerId, leekId);
    // Casse comprise : Leek Wars garde la casse des chemins ; le chemin envoyé est celui de l'arbre.
    const path = files.find((f) => f === asked) ?? files.find((f) => f.toLowerCase() === asked.toLowerCase());
    if (!path) throw new HttpsError("failed-precondition", `L'IA ${asked} n'existe pas sur le compte : déploie-la d'abord.`);
    // Verrou relu juste avant l'écriture : un déploiement a pu démarrer pendant la lecture de l'arbre.
    if (await deployingMessage(farmerId)) throw new HttpsError("failed-precondition", "HQ écrit les IA de ce compte (déploiement en cours) : réessaie une fois le compte déployé.");
    await lwAuth(farmerId, "POST", "leek/set-ai", { leek_id: leekId, ai_path: path });
    const after = await treeAndCurrent(farmerId, leekId);
    if (after.current !== null && after.current.toLowerCase() !== path.toLowerCase()) {
      console.warn(`Affectation de ${name} : demandé ${path}, relu ${after.current}`);
    }
    return { ok: true, current: after.current ?? path };
  } catch (e) {
    throw lwHttpsError(e);
  }
});
