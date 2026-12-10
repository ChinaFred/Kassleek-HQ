import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { deployingMessage } from "./deployLock";
import { lwGet } from "./leekwars";
import { lwAuth, LwError, NoCredentials } from "./session";
import { ACCOUNTS_KEY } from "./crypto";
import { requireMember } from "./access";
import { kindOf, ourSide } from "./fightSet";
import { unpack } from "./rawStore";

/**
 * « Rejouer en défi » : relance un combat solo rangé en défi (`garden/start-solo-challenge`), même seed, même côté, contre
 * le même adversaire (qui joue son IA du jour). Le défi est rangé comme un combat lancé depuis l'app (`fights/{id}` en
 * attente, repris par `refreshPending`), avec `replayOf` (combat d'origine), `seed` et `side`. Contexte Leek Wars 1 (défi) :
 * hors des statistiques (`fightSet.rejectReason`). Fonction pure testée par `test/replay.test.js`.
 */

/** Défis lancés par membre et par jour. */
const DAILY_REPLAYS = 20;
const MAX_SEED = 2147483647;

export type ReplayPlan = { leekId: number; targetId: number; seed: number; side: "left" | "right" };
export type ReplayRefusal = { reason: "not-solo" | "no-seed" | "not-ours"; message: string };

/**
 * Défi qui rejoue le combat `fight` (détail de `fight/get`) vu par nos poireaux `us` (résumé rangé) : notre poireau, son
 * adversaire, la seed et notre côté (camp 1 : « left », camp 2 : « right », comme le client officiel). Refus : pas un 1 contre 1
 * classé entre poireaux (test contre robots compris), camp introuvable, seed absente.
 */
export function replayPlan(fight: any, us: { id?: unknown }[] | undefined): ReplayPlan | ReplayRefusal {
  const notSolo: ReplayRefusal = { reason: "not-solo", message: "Seul un combat solo contre un autre poireau se rejoue en défi." };
  if (kindOf(fight) !== "solo" || fight?.context === 0) return notSolo;
  const side = ourSide(fight, us);
  if (side == null) return { reason: "not-ours", message: "Aucun de tes poireaux dans ce combat." };
  const mine = fight[`leeks${side}`] ?? [];
  const theirs = fight[`leeks${side === 1 ? 2 : 1}`] ?? [];
  if (mine.length !== 1 || theirs.length !== 1) return notSolo;
  const leekId = Number(mine[0]?.id), targetId = Number(theirs[0]?.id);
  if (!(leekId > 0) || !(targetId > 0) || !Number.isInteger(targetId)) return notSolo;
  const seed = fight.seed;
  if (!Number.isInteger(seed) || seed < 1 || seed > MAX_SEED) {
    return { reason: "no-seed", message: "Leek Wars ne donne pas la graine de ce combat : impossible de le rejouer à l'identique." };
  }
  return { leekId, targetId, seed, side: side === 1 ? "left" : "right" };
}

/** Raison (`details.reason`) et message d'un refus de Leek Wars au lancement du défi. */
export function challengeRefusal(code: string): { reason: string; message: string } {
  const c = code.replace(/^error_/, "").replace(/^fight_/, "");
  switch (c) {
    case "not_enough_challenges":
    case "not_enought_challenges":
      return { reason: "no-challenges", message: "Plus de défis disponibles aujourd'hui sur ce compte." };
    case "no_such_enemy":
      return { reason: "target-gone", message: "Cet adversaire n'existe plus sur Leek Wars." };
    case "enemy_not_valid_ai":
      return { reason: "target-invalid-ai", message: "L'IA de cet adversaire n'est pas valide : Leek Wars refuse le défi." };
    case "opponent_is_your_account":
    case "opponent_is_your_leek":
      return { reason: "own-opponent", message: "Leek Wars refuse un défi contre un de tes poireaux ou de tes comptes." };
    case "already_has_fight_in_generation":
      return { reason: "busy", message: "Un combat est déjà en cours de génération : réessaie dans un instant." };
    case "no_such_leek":
    case "not_your_leek":
      return { reason: "not-ours", message: "Leek Wars ne reconnaît pas ce poireau comme le tien." };
    default:
      return { reason: "leekwars", message: `Leek Wars refuse le défi : ${code}` };
  }
}

/** Détail du combat : rangé (`fightRaw`), sinon relu sur Leek Wars (détail public). */
async function fightOf(id: number): Promise<any> {
  const raw = await getFirestore().doc(`fightRaw/${id}`).get();
  const packed = raw.get("fight");
  if (packed) return unpack(packed);
  return lwGet<any>(`fight/get/${id}`);
}

/**
 * `replayChallenge({fightId})` : rejoue en défi un combat solo de l'appelant. Poireau, adversaire, seed et côté sont déduits
 * du combat rangé, jamais reçus de l'app. Plafond de 20 défis par jour et par membre (rendu si Leek Wars refuse). Rend
 * `{fightId}` du défi lancé. Refus : `failed-precondition` avec `details.reason` (`replayPlan`, `challengeRefusal`, `deploying`).
 */
export const replayChallenge = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 60 }, async (req) => {
  const uid = await requireMember(req);
  const id = Number(req.data?.fightId);
  if (!Number.isInteger(id) || id <= 0) throw new HttpsError("invalid-argument", "Combat inconnu.");
  const db = getFirestore();
  const doc = await db.doc(`fights/${id}`).get();
  if (!doc.exists || doc.get("ownerUid") !== uid) throw new HttpsError("not-found", "Combat inconnu.");
  if (doc.get("status") !== "done") throw new HttpsError("failed-precondition", "Combat pas encore terminé.");
  const farmerId = Number(doc.get("farmerId"));
  let fight: any;
  try {
    fight = await fightOf(id);
  } catch (e: any) {
    console.error(`Rejeu du combat ${id} : détail illisible`, e?.message ?? e);
    throw new HttpsError("unavailable", "Détail du combat illisible sur Leek Wars : réessaie.");
  }
  const plan = replayPlan(fight, doc.get("us"));
  if ("reason" in plan) throw new HttpsError("failed-precondition", plan.message, { reason: plan.reason });
  const busy = await deployingMessage(farmerId);
  if (busy) throw new HttpsError("failed-precondition", busy, { reason: "deploying" });
  const quota = db.doc(`usage/replays-${uid}-${new Date().toISOString().slice(0, 10)}`);
  await db.runTransaction(async (t) => {
    const used = Number((await t.get(quota)).get("count") ?? 0);
    if (used >= DAILY_REPLAYS) {
      throw new HttpsError("resource-exhausted", `Limite de ${DAILY_REPLAYS} rejeux en défi par jour atteinte.`, { reason: "quota" });
    }
    t.set(quota, { count: used + 1, uid }, { merge: true });
  });
  let fightId: number;
  try {
    const res: any = await lwAuth(farmerId, "POST", "garden/start-solo-challenge", {
      leek_id: plan.leekId, target_id: plan.targetId, seed: plan.seed, side: plan.side,
    });
    // Le client officiel lit `fight`, la description de l'API annonce `fight_id`.
    fightId = Number(res?.fight ?? res?.fight_id ?? res?.id);
    if (!Number.isInteger(fightId) || fightId <= 0) {
      console.error(`Rejeu du combat ${id} : réponse inattendue`, JSON.stringify(res)?.slice(0, 300));
      throw new HttpsError("internal", "Réponse inattendue de Leek Wars au lancement du défi.", { reason: "leekwars" });
    }
  } catch (e: any) {
    // Défi pas lancé : plafond du jour rendu.
    await quota.update({ count: FieldValue.increment(-1) })
      .catch((w: any) => console.error(`Rejeu du combat ${id} : plafond non rendu`, w?.message ?? w));
    console.error(`Rejeu du combat ${id} refusé`, e?.message ?? e);
    if (e instanceof HttpsError) throw e;
    if (e instanceof LwError) {
      const r = challengeRefusal(e.code);
      throw new HttpsError("failed-precondition", r.message, { reason: r.reason, code: e.code });
    }
    if (e instanceof NoCredentials) throw new HttpsError("failed-precondition", e.message, { reason: "credentials" });
    throw new HttpsError("unavailable", String(e?.message ?? e), { reason: "leekwars" });
  }
  // Rangé comme un combat lancé depuis l'app : `refreshPending` le relève et y fusionne son résumé.
  await db.doc(`fights/${fightId}`).set({
    id: fightId, ownerUid: uid, farmerId, leekId: plan.leekId, leekName: String(doc.get("usNames")?.[0] ?? doc.get("leekName") ?? plan.leekId),
    kind: "solo", compositionId: null, status: "pending", launchedAt: FieldValue.serverTimestamp(), source: "app",
    replayOf: id, seed: plan.seed, side: plan.side,
  });
  return { fightId };
});
