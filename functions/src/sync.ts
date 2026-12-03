import { onCall, HttpsError, CallableRequest } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { lwGet, lwLogin } from "./leekwars";
import { ACCOUNTS_KEY, encrypt } from "./crypto";

function requireAdmin(req: CallableRequest) {
  if (req.auth?.token.admin !== true) throw new HttpsError("permission-denied", "Réservé à l'administrateur.");
}

const STATS = ["life", "strength", "wisdom", "agility", "resistance", "science", "magic", "frequency", "tp", "mp", "cores", "ram"];

/**
 * Ajoute un compte par identifiant et mot de passe Leek Wars. Le mot de passe est vérifié auprès de Leek Wars,
 * chiffré (AES-256-GCM) et rangé dans `accountSecrets`, que les règles Firestore ferment à tout client.
 * Il n'est jamais journalisé ni renvoyé.
 */
export const addAccount = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  requireAdmin(req);
  const login = String(req.data?.login ?? "").trim();
  const password = String(req.data?.password ?? "");
  if (!login || !password) throw new HttpsError("invalid-argument", "Identifiant et mot de passe requis.");
  const session = await lwLogin(login, password).catch((e) => {
    throw new HttpsError("unavailable", e.message);
  });
  if (!session) throw new HttpsError("unauthenticated", "Leek Wars refuse cet identifiant ou ce mot de passe.");
  const farmerId = session.farmer.id;
  if (!Number.isInteger(farmerId) || farmerId <= 0) throw new HttpsError("internal", "Réponse inattendue de Leek Wars.");
  const db = getFirestore();
  const batch = db.batch();
  batch.set(db.doc(`accounts/${farmerId}`), { farmerId, name: session.farmer.name, login, addedAt: FieldValue.serverTimestamp() }, { merge: true });
  batch.set(db.doc(`accountSecrets/${farmerId}`), { password: encrypt(password, `account:${farmerId}`), updatedAt: FieldValue.serverTimestamp() });
  await batch.commit();
  return { name: session.farmer.name };
});

/** Synchronise catalogue d'items, comptes, équipes et poireaux. L'échec d'un compte n'arrête pas les autres. */
export const syncAccounts = onCall({ timeoutSeconds: 300 }, async (req) => {
  requireAdmin(req);
  const db = getFirestore();

  // Catalogue indexé par id d'objet (« item ») : c'est ce que renvoient leek/get (champ `template`) et les combats
  // (`equipment`). Pour une arme, l'id d'objet est `item` (≠ `id`, ≠ `template`) ; pour une puce, c'est `id`.
  const [{ weapons }, { chips }] = await Promise.all([
    lwGet<{ weapons: Record<string, any> }>("weapon/get-all"),
    lwGet<{ chips: Record<string, any> }>("chip/get-all"),
  ]);
  const catalog: Record<string, any> = {};
  for (const w of Object.values(weapons)) catalog[`weapon_${w.item}`] = { kind: "weapon", name: w.name, level: w.level };
  for (const c of Object.values(chips)) catalog[`chip_${c.item ?? c.id}`] = { kind: "chip", name: c.name, level: c.level };
  await db.doc("meta/catalog").set({ items: catalog, syncedAt: FieldValue.serverTimestamp() });

  const accounts = await db.collection("accounts").get();
  const result = { ok: 0, failed: [] as string[] };
  for (const acc of accounts.docs) {
    const farmerId = acc.get("farmerId");
    try {
      const { farmer } = await lwGet<{ farmer: any }>(`farmer/get/${farmerId}`);
      const team = farmer.team ? { id: farmer.team.id, name: farmer.team.name } : null;
      const batch = db.batch();
      if (team) batch.set(db.doc(`teams/${team.id}`), { ...team, syncedAt: FieldValue.serverTimestamp() }, { merge: true });
      for (const id of Object.keys(farmer.leeks ?? {})) {
        const leek = await lwGet<any>(`leek/get/${id}`); // réponse non enveloppée, contrairement à farmer/get
        const stats: Record<string, number> = {};
        for (const s of STATS) stats[s] = leek[`total_${s}`] ?? leek[s] ?? 0;
        batch.set(db.doc(`leeks/${leek.id}`), {
          id: leek.id, name: leek.name, level: leek.level, talent: leek.talent,
          farmerId, farmerName: farmer.name, teamId: team?.id ?? null, teamName: team?.name ?? null,
          stats,
          weapons: (leek.weapons ?? []).map((w: any) => w.template),
          chips: (leek.chips ?? []).map((c: any) => c.template),
          maxWeapons: leek.max_weapons, maxChips: leek.max_chips,
          victories: leek.victories, defeats: leek.defeats, draws: leek.draws,
          syncedAt: FieldValue.serverTimestamp(),
        });
      }
      batch.set(acc.ref, { name: farmer.name, talent: farmer.talent, teamId: team?.id ?? null, teamName: team?.name ?? null,
        syncedAt: FieldValue.serverTimestamp(), lastError: null }, { merge: true });
      await batch.commit();
      result.ok++;
    } catch (e: any) {
      console.error(`Synchro du fermier ${farmerId} échouée`, e);
      await acc.ref.set({ lastError: String(e?.message ?? e), lastErrorAt: FieldValue.serverTimestamp() }, { merge: true });
      result.failed.push(String(farmerId));
    }
  }
  return result;
});
