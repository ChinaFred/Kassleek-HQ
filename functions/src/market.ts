import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { requireMember, ownedDoc } from "./access";
import { lwAuth, LwError, NoCredentials } from "./session";
import { ACCOUNTS_KEY } from "./crypto";
import { syncOne } from "./sync";

/** Types d'objets du marché (`ItemType` du front officiel) : seules les armes et les puces s'achètent dans l'app. */
const KINDS: Record<number, "weapon" | "chip"> = { 1: "weapon", 2: "chip" };
/** Délai entre deux lectures des prix du marché pendant les synchros. */
const MARKET_TTL_MS = 6 * 3600 * 1000;
/** Plafond d'achats par jour et par utilisateur. */
const DAILY_BUYS = 30;

type MarketItem = { id: number; type: number; level: number; price: number | null; buyable: boolean };

/**
 * Objets du marché, vus par le compte `farmerId` (session). La réponse est indexée par rang (`"0"`, `"1"`…), pas par
 * identifiant d'objet : chercher un objet avec `findItem`, jamais par `items[id]`.
 */
async function marketOf(farmerId: number): Promise<Record<string, MarketItem>> {
  const res = await lwAuth<{ items: Record<string, MarketItem> }>(farmerId, "GET", "market/get-item-templates");
  return res.items ?? {};
}

/** Arme ou puce d'identifiant `itemId` dans la réponse du marché (indexée par rang). */
export function findItem(items: Record<string, MarketItem>, itemId: number): MarketItem | undefined {
  return Object.values(items).find((it) => it?.id === itemId && KINDS[it.type] !== undefined);
}

/**
 * Recopie le prix en habs et le statut « achetable » des armes et puces dans `meta/catalog.items` (champs `price`,
 * `buyable`), au plus toutes les MARKET_TTL_MS. Appelé par la synchro d'un compte ; un échec est journalisé sans
 * bloquer la synchro.
 */
export async function syncMarket(farmerId: number) {
  const ref = getFirestore().doc("meta/catalog");
  const cat = (await ref.get()).data();
  const at: number = cat?.marketAt?.toMillis?.() ?? 0;
  if (!cat?.items || Date.now() - at < MARKET_TTL_MS) return;
  const items = await marketOf(farmerId);
  // Un objet absent du marché (objet spécial, ou retiré de la vente) n'est plus achetable. Une liste d'armes et de puces
  // vide ou presque (réponse inattendue) ne remet rien à faux et laisse le marché être relu au prochain passage.
  const complete = Object.values(items).filter((it) => KINDS[it.type]).length >= 50;
  const update: Record<string, unknown> = complete ? { marketAt: FieldValue.serverTimestamp() } : {};
  for (const [key, info] of complete ? Object.entries(cat.items as Record<string, any>) : []) {
    if (info?.kind === "weapon" || info?.kind === "chip") update[`items.${key}.buyable`] = false;
  }
  for (const it of Object.values(items)) {
    const key = `${KINDS[it.type]}_${it.id}`;
    if (!KINDS[it.type] || !cat.items[key]) continue;
    update[`items.${key}.price`] = typeof it.price === "number" ? it.price : null;
    update[`items.${key}.buyable`] = it.buyable === true;
  }
  await ref.update(update);
}

const BUY_ERRORS: Record<string, string> = {
  not_enough_habs: "Pas assez de habs sur ce compte.",
  item_not_buyable: "Cet objet ne s'achète pas en habs.",
};

/**
 * Achète en habs une arme ou une puce pour le compte `farmerId` (J10), une à la fois, après confirmation dans l'app.
 * Prix, statut et habs sont relus sur Leek Wars juste avant : `expectedPrice` (prix affiché) doit être le prix courant.
 * L'objet arrive dans l'inventaire du compte, puis le compte est resynchronisé. Jamais de cristaux.
 */
export const buyItem = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const farmerId = Number(req.data?.farmerId);
  const itemId = Number(req.data?.itemId);
  const expected = Number(req.data?.expectedPrice);
  if (!Number.isInteger(farmerId) || !Number.isInteger(itemId) || !Number.isFinite(expected)) {
    throw new HttpsError("invalid-argument", "Achat invalide.");
  }
  await ownedDoc(`accounts/${farmerId}`, uid, "Compte inconnu.");
  const db = getFirestore();
  // Plafond porté par les achats faits (compté après le POST réussi) ; vérifié avant pour ne pas le dépasser.
  const counter = db.doc(`usage/buy-${uid}-${new Date().toISOString().slice(0, 10)}`);
  if ((((await counter.get()).get("calls") as number | undefined) ?? 0) >= DAILY_BUYS) {
    throw new HttpsError("resource-exhausted", `Plafond de ${DAILY_BUYS} achats par jour atteint.`);
  }
  const refuse = (e: any): never => {
    if (e instanceof HttpsError) throw e;
    if (e instanceof LwError) throw new HttpsError("failed-precondition", BUY_ERRORS[e.code] ?? `Leek Wars refuse : ${e.code}`);
    if (e instanceof NoCredentials) throw new HttpsError("failed-precondition", e.message);
    console.error(`Achat de ${itemId} pour ${farmerId} échoué`, e?.message ?? e);
    throw new HttpsError("unavailable", String(e?.message ?? e));
  };
  let price: number;
  // Exemplaires de l'objet et habs du compte avant l'achat : comparés après, pour savoir s'il a vraiment eu lieu.
  let before = 0;
  let habsBefore = 0;
  const owned = (farmer: any) => [...(farmer?.weapons ?? []), ...(farmer?.chips ?? [])]
    .filter((x: any) => Number(x?.template) === itemId)
    .reduce((n: number, x: any) => n + (Number(x?.quantity) || 1), 0);
  try {
    const item = findItem(await marketOf(farmerId), itemId);
    if (!item || !KINDS[item.type]) throw new HttpsError("not-found", "Objet absent du marché.");
    if (!item.buyable || typeof item.price !== "number") throw new HttpsError("failed-precondition", BUY_ERRORS.item_not_buyable);
    if (item.price !== expected) {
      throw new HttpsError("failed-precondition", `Le prix a changé : ${item.price} habs. Rouvre la fiche pour confirmer.`);
    }
    const self = await lwAuth<{ farmer: any }>(farmerId, "GET", "farmer/get-from-token");
    const habs = Number(self.farmer?.habs ?? 0);
    before = owned(self.farmer);
    habsBefore = habs;
    if (habs < item.price) throw new HttpsError("failed-precondition", `${BUY_ERRORS.not_enough_habs} (${habs} pour ${item.price}).`);
    price = item.price;
  } catch (e: any) {
    return refuse(e);
  }
  try {
    await lwAuth(farmerId, "POST", "market/buy-habs-quantity", { item_id: itemId, quantity: 1 });
  } catch (e: any) {
    // Refus explicite de Leek Wars : rien n'est acheté. Autre erreur (réseau, délai) : l'achat a pu passer.
    if (e instanceof LwError || e instanceof NoCredentials) return refuse(e);
    console.error(`Achat de ${itemId} pour ${farmerId} : réponse perdue`, e?.message ?? e);
    throw new HttpsError("unavailable", "Réponse de Leek Wars perdue : l'achat a pu passer. Lance une synchro et vérifie l'inventaire avant de racheter.");
  }
  // Leek Wars a répondu sans erreur : on vérifie que l'objet est bien arrivé (ou que les habs ont baissé).
  let after: any = null;
  try {
    after = (await lwAuth<{ farmer: any }>(farmerId, "GET", "farmer/get-from-token")).farmer;
  } catch (e: any) {
    console.error(`Achat de ${itemId} pour ${farmerId} : inventaire non relu`, e?.message ?? e);
  }
  if (after && owned(after) <= before && Number(after.habs ?? habsBefore) >= habsBefore) {
    console.error(`Achat de ${itemId} pour ${farmerId} : Leek Wars a répondu sans ajouter l'objet`);
    // Compté quand même dans le plafond (habs à 0) : une détection fausse reste bornée.
    await db.runTransaction(async (t) => {
      const n = ((await t.get(counter)).get("calls") as number | undefined) ?? 0;
      t.set(counter, { calls: n + 1, uid }, { merge: true });
    });
    throw new HttpsError("failed-precondition", "Leek Wars n'a pas confirmé l'achat (objet absent de l'inventaire, habs inchangés). Lance une synchro et vérifie l'inventaire avant de racheter.");
  }
  await db.runTransaction(async (t) => {
    const n = ((await t.get(counter)).get("calls") as number | undefined) ?? 0;
    t.set(counter, { calls: n + 1, uid, habs: FieldValue.increment(price) }, { merge: true });
  });
  // L'achat est fait : un échec de la synchro ne doit pas le faire passer pour raté (risque de double achat).
  const synced = await syncOne(farmerId).then(() => true, (e: any) => {
    console.error(`Synchro après achat du fermier ${farmerId} échouée`, e?.message ?? e);
    return false;
  });
  return { ok: true, synced };
});
