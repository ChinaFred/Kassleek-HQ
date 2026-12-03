import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { lwGet } from "./leekwars";
import { lwAuth, LwError, NoCredentials } from "./session";
import { ACCOUNTS_KEY } from "./crypto";
import { requireMember, ownedDoc } from "./access";


function toHttps(e: any): HttpsError {
  if (e instanceof HttpsError) return e;
  if (e instanceof LwError) return new HttpsError("failed-precondition", LW_ERRORS[e.code] ?? `Leek Wars refuse : ${e.code}`);
  if (e instanceof NoCredentials) return new HttpsError("failed-precondition", e.message);
  return new HttpsError("unavailable", String(e?.message ?? e));
}

const LW_ERRORS: Record<string, string> = {
  error_fight_target_not_in_garden: "Cet adversaire n'est plus disponible : recharge la liste.",
  not_enough_fights: "Plus de combats disponibles aujourd'hui sur ce compte.",
  no_such_leek: "Poireau introuvable.",
};

const leekOf = (leekId: number, uid: string) => ownedDoc(`leeks/${leekId}`, uid, "Poireau inconnu : lance une synchro.");

/** Combats restants et options du potager pour un compte. */
export const gardenStatus = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const farmerId = Number(req.data?.farmerId);
  await ownedDoc(`accounts/${farmerId}`, uid, "Compte inconnu.");
  try {
    const { garden } = await lwAuth<{ garden: any }>(farmerId, "GET", "garden/get");
    return { fights: garden.fights, maxFights: garden.max_fights, farmerEnabled: garden.farmer_enabled, teamEnabled: garden.team_enabled };
  } catch (e) {
    throw toHttps(e);
  }
});

/** Adversaires proposés par Leek Wars pour un poireau. */
export const fightOpponents = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const leek = await leekOf(Number(req.data?.leekId), uid);
  try {
    const { opponents } = await lwAuth<{ opponents: any[] }>(leek.farmerId, "GET", `garden/get-leek-opponents/${leek.id}`);
    return opponents.map((o) => ({ id: o.id, name: o.name, level: o.level, talent: o.talent }));
  } catch (e) {
    throw toHttps(e);
  }
});

/**
 * Lance `count` combats solo pour un poireau (1 à 20). Avec `targetId`, contre cet adversaire (count = 1) ;
 * sinon, à chaque combat, un adversaire tiré au hasard parmi ceux proposés. S'arrête au premier refus.
 */
export const startFights = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 120 }, async (req) => {
  const uid = await requireMember(req);
  const leek = await leekOf(Number(req.data?.leekId), uid);
  const targetId = req.data?.targetId == null ? null : Number(req.data.targetId);
  const count = targetId != null ? 1 : Math.min(20, Math.max(1, Number(req.data?.count) || 1));
  const db = getFirestore();
  const started: number[] = [];
  let stoppedBy: string | null = null;
  for (let i = 0; i < count; i++) {
    try {
      let target = targetId;
      if (target == null) {
        const { opponents } = await lwAuth<{ opponents: any[] }>(leek.farmerId, "GET", `garden/get-leek-opponents/${leek.id}`);
        if (!opponents.length) throw new HttpsError("failed-precondition", "Aucun adversaire proposé.");
        target = opponents[Math.floor(Math.random() * opponents.length)].id;
      }
      const res: any = await lwAuth(leek.farmerId, "POST", "garden/start-solo-fight", { leek_id: leek.id, target_id: target });
      const fightId = Number(res?.fight ?? res?.fight_id ?? res?.id);
      if (!Number.isInteger(fightId)) throw new HttpsError("internal", "Réponse inattendue de Leek Wars au lancement.");
      await db.doc(`fights/${fightId}`).set({
        id: fightId, ownerUid: uid, farmerId: leek.farmerId, leekId: leek.id, leekName: leek.name, kind: "solo",
        status: "pending", launchedAt: FieldValue.serverTimestamp(), source: "app",
      });
      started.push(fightId);
    } catch (e: any) {
      stoppedBy = toHttps(e).message;
      console.error(`Lancement de combat pour ${leek.name} arrêté`, stoppedBy);
      break;
    }
  }
  if (!started.length && stoppedBy) throw new HttpsError("failed-precondition", stoppedBy);
  return { started, stoppedBy };
});

/** Résumé d'un combat du point de vue de nos comptes. Exporté pour l'import de l'historique (J5). */
export function summarizeFight(f: any, ourFarmers: Set<number>) {
  const sideOf = (n: 1 | 2) => Object.keys(f[`farmers${n}`] ?? {}).some((id) => ourFarmers.has(Number(id)));
  const our: 1 | 2 | null = sideOf(1) ? 1 : sideOf(2) ? 2 : null;
  const other = our === 1 ? 2 : 1;
  const before = (n: number) => new Map((f.report?.[`leeks${n}`] ?? []).map((l: any) => [l.id ?? l.name, l.talent]));
  // data.leeks : ids d'entités du combat (0, 1…), pas ids de poireaux ; on apparie par nom (hors invocations).
  const atFight = new Map((f.data?.leeks ?? []).filter((l: any) => !l.summon).map((l: any) => [l.name, l]));
  const side = (n: number) => (f[`leeks${n}`] ?? []).map((l: any) => {
    const d: any = atFight.get(l.name) ?? {};
    const b = before(n);
    return {
      id: l.id, name: l.name, level: l.level, farmerId: l.farmer ?? null,
      talent: b.get(l.id) ?? b.get(l.name) ?? l.talent ?? null,
      stats: d.life == null ? null : { life: d.life, strength: d.strength, wisdom: d.wisdom, agility: d.agility, resistance: d.resistance,
        science: d.science, magic: d.magic, frequency: d.frequency, tp: d.tp, mp: d.mp },
      equipment: d.equipment ? { weapons: d.equipment.weapons ?? [], chips: d.equipment.chips ?? [] } : null,
    };
  });
  const result = f.winner === 0 ? "draw" : our == null ? null : f.winner === our ? "win" : "loss";
  return {
    id: f.id, date: f.date, type: f.type, context: f.context, winner: f.winner, duration: f.report?.duration ?? null,
    result, us: our ? side(our) : [], them: our ? side(other) : [],
  };
}

/** Met à jour les combats lancés par l'appelant et pas encore terminés. */
export const refreshFights = onCall(async (req) => {
  const uid = await requireMember(req);
  const db = getFirestore();
  const pending = await db.collection("fights").where("ownerUid", "==", uid).where("status", "==", "pending").limit(30).get();
  if (pending.empty) return { done: 0, pending: 0 };
  const mine = await db.collection("accounts").where("ownerUid", "==", uid).get();
  const ourFarmers = new Set(mine.docs.map((d) => d.get("farmerId") as number));
  let done = 0;
  for (const doc of pending.docs) {
    try {
      const f = await lwGet<any>(`fight/get/${doc.id}`);
      if (f.status !== 2) continue; // 2 : combat terminé
      await doc.ref.set({ ...summarizeFight(f, ourFarmers), status: "done", doneAt: FieldValue.serverTimestamp() }, { merge: true });
      done++;
    } catch (e: any) {
      console.error(`Combat ${doc.id} illisible`, e?.message);
    }
  }
  return { done, pending: pending.size - done };
});
