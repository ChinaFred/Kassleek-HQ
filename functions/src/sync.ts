import { onCall, HttpsError, CallableRequest } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { lwGet } from "./leekwars";

function requireAdmin(req: CallableRequest) {
  if (req.auth?.token.admin !== true) throw new HttpsError("permission-denied", "Réservé à l'administrateur.");
}

const STATS = ["life", "strength", "wisdom", "agility", "resistance", "science", "magic", "frequency", "tp", "mp", "cores", "ram"];

/** Ajoute un compte (fermier) à suivre, par son identifiant Leek Wars. */
export const addAccount = onCall(async (req) => {
  requireAdmin(req);
  const farmerId = Number(req.data?.farmerId);
  if (!Number.isInteger(farmerId) || farmerId <= 0) throw new HttpsError("invalid-argument", "Numéro de fermier invalide : copie l'adresse de sa page sur leekwars.com (…/farmer/12345).");
  const { farmer } = await lwGet<{ farmer: any }>(`farmer/get/${farmerId}`).catch((e) => {
    throw new HttpsError("not-found", `Fermier ${farmerId} introuvable : ${e.message}`);
  });
  await getFirestore().doc(`accounts/${farmerId}`).set({ farmerId, name: farmer.name, addedAt: FieldValue.serverTimestamp() }, { merge: true });
  return { name: farmer.name };
});

/** Synchronise catalogue d'items, comptes, équipes et poireaux. L'échec d'un compte n'arrête pas les autres. */
export const syncAccounts = onCall({ timeoutSeconds: 300 }, async (req) => {
  requireAdmin(req);
  const db = getFirestore();

  // Catalogue : template -> nom, niveau (pour afficher les items et leurs images).
  const [{ weapons }, { chips }] = await Promise.all([
    lwGet<{ weapons: Record<string, any> }>("weapon/get-all"),
    lwGet<{ chips: Record<string, any> }>("chip/get-all"),
  ]);
  const catalog: Record<string, any> = {};
  for (const w of Object.values(weapons)) catalog[`weapon_${w.template}`] = { kind: "weapon", name: w.name, level: w.level };
  for (const c of Object.values(chips)) catalog[`chip_${c.template}`] = { kind: "chip", name: c.name, level: c.level };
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
        const { leek } = await lwGet<{ leek: any }>(`leek/get/${id}`);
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
