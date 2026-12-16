import { onCall, HttpsError } from "firebase-functions/v2/https";
import { tournamentRows, aiHistoryRows, signatureOf } from "./classicTournaments";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { requireMember, ownedDoc } from "./access";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { lwGet, lwLogin } from "./leekwars";
import { lwAuth, LwError, NoCredentials, CredentialsRefused } from "./session";
import { ACCOUNTS_KEY, encrypt } from "./crypto";
import { syncMarket } from "./market";
import { refreshPending } from "./fights";
import { planEquip, EquipLeek, Kind } from "./equipPlan";
import { quota } from "./github";
import { cached } from "./firestoreCache";


/** Équipements par jour et par utilisateur, `equip` et `equipTarget` confondus (chacun appelle Leek Wars puis resynchronise). */
const DAILY_EQUIPS = 200;
const equipQuota = (uid: string) => quota(uid, "equip", DAILY_EQUIPS, `Plafond de ${DAILY_EQUIPS} équipements par jour atteint.`);

const STATS = ["life", "strength", "wisdom", "agility", "resistance", "science", "magic", "frequency", "tp", "mp", "cores", "ram"];

/**
 * Ajoute un compte par identifiant et mot de passe Leek Wars. Le mot de passe est vérifié auprès de Leek Wars,
 * chiffré (AES-256-GCM) et rangé dans `accountSecrets`, que les règles Firestore ferment à tout client.
 * Il n'est jamais journalisé ni renvoyé.
 */
export const addAccount = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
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
  // Transaction : deux membres qui ajoutent le même compte en même temps ne peuvent pas se le voler.
  await db.runTransaction(async (t) => {
    const current = (await t.get(db.doc(`accounts/${farmerId}`))).get("ownerUid");
    if (current && current !== uid) throw new HttpsError("already-exists", "Ce compte Leek Wars est déjà suivi par un autre utilisateur.");
    t.set(db.doc(`accounts/${farmerId}`), { farmerId, ownerUid: uid, name: session.farmer.name, login, addedAt: FieldValue.serverTimestamp(), credentialsRefusedAt: FieldValue.delete() }, { merge: true });
    t.set(db.doc(`accountSecrets/${farmerId}`), { password: encrypt(password, `account:${farmerId}`), updatedAt: FieldValue.serverTimestamp() });
  });
  return { name: session.farmer.name };
});

/** Traductions françaises publiques du front officiel (leek-wars/leek-wars, `src/lang/fr/{file}.json`), jamais copiées
 * dans ce dépôt : noms des objets (lus à chaque synchro ; en cas d'échec, l'app affiche le nom anglais du jeu) et
 * libellés des effets (recommandations, J9). Échec journalisé, rend un objet vide. */
export async function frenchTexts(file: "weapon" | "chip" | "effect" | "leekscript" | "entity" | "component"): Promise<Record<string, string>> {
  try {
    const r = await fetch(`https://raw.githubusercontent.com/leek-wars/leek-wars/master/src/lang/fr/${file}.json`,
      { signal: AbortSignal.timeout(10_000) });
    if (!r.ok) throw new Error(`HTTP ${r.status}`);
    const data = await r.json();
    return data && typeof data === "object" ? data : {};
  } catch (e) {
    console.error(`Traductions françaises (${file}) illisibles`, e);
    return {};
  }
}

/**
 * Libellés français des effets (`effect.json`), gardés 24 h dans `meta/effectLabels` au lieu d'être relus sur GitHub à chaque
 * recommandation ou question. Relecture en échec : derniers libellés rangés, sinon objet vide (effets affichés par numéro).
 */
export function effectLabels(): Promise<Record<string, string>> {
  return cached("meta/effectLabels", 24 * 3600 * 1000, async () => {
    const t = await frenchTexts("effect");
    return { value: t, keep: Object.keys(t).length > 0 };
  });
}

/** Catalogue indexé par id d'objet (« item ») : c'est ce que renvoient leek/get (champ `template`), l'inventaire et les
 * combats (`equipment`). Pour une arme, l'id d'objet est `item` (≠ `id`, ≠ `template`) ; pour une puce, c'est `id`. */
export async function syncCatalog() {
  const [{ weapons }, { chips }, frWeapons, frChips] = await Promise.all([
    lwGet<{ weapons: Record<string, any> }>("weapon/get-all"),
    lwGet<{ chips: Record<string, any> }>("chip/get-all"),
    frenchTexts("weapon"),
    frenchTexts("chip"),
  ]);
  const items: Record<string, any> = {};
  // Les actions d'un combat portent le template de l'objet : index template -> id d'objet, pour les indicateurs (J8).
  const templates: Record<"weapon" | "chip", Record<string, number>> = { weapon: {}, chip: {} };
  // Effets et portée : la fiche d'un objet les affiche et simule leur valeur selon les caractéristiques.
  const effects = (l: any) => (Array.isArray(l) ? l : []).map((e: any) => ({
    id: e.id ?? null, value1: e.value1 ?? 0, value2: e.value2 ?? 0, turns: e.turns ?? 0, targets: e.targets ?? 0,
    modifiers: e.modifiers ?? 0,
  }));
  const details = (o: any) => ({
    cost: o.cost ?? null, minRange: o.min_range ?? null, maxRange: o.max_range ?? null, los: o.los ?? null,
    maxUses: o.max_uses ?? null,
    effects: effects(o.effects), passiveEffects: effects(o.passive_effects),
  });
  const fr = (names: Record<string, string>, name: string) => (typeof names[name] === "string" ? names[name] : null);
  for (const w of Object.values(weapons)) {
    if (w.template != null) templates.weapon[w.template] = w.item;
    items[`weapon_${w.item}`] = { kind: "weapon", name: w.name, fr: fr(frWeapons, w.name), level: w.level, ...details(w) };
  }
  for (const c of Object.values(chips)) {
    if (c.template != null) templates.chip[c.template] = c.item ?? c.id;
    items[`chip_${c.item ?? c.id}`] = { kind: "chip", name: c.name, fr: fr(frChips, c.name), level: c.level, cooldown: c.cooldown ?? null, ...details(c) };
  }
  // Fusion : les prix du marché (`price`, `buyable`, écrits par `syncMarket`) restent d'une resynchro à l'autre.
  await getFirestore().doc("meta/catalog").set({ items, templates, syncedAt: FieldValue.serverTimestamp() }, { merge: true });
}

/**
 * Noms des composants par id d'objet (`item/get-all`, type 8 ; nom français du front officiel quand il existe), gardés 24 h
 * dans `meta/componentNames`. Relecture en échec : derniers noms rangés, sinon objet vide (composant affiché par numéro).
 */
const COMPONENT_TYPE = 8;
export function componentNames(): Promise<Record<string, string>> {
  return cached("meta/componentNames", 24 * 3600 * 1000, async () => {
    try {
      const [items, fr] = await Promise.all([lwGet<Record<string, any>>("item/get-all"), frenchTexts("component")]);
      const value: Record<string, string> = {};
      for (const it of Object.values(items ?? {})) {
        if (it?.type === COMPONENT_TYPE && typeof it.name === "string") value[String(it.id)] = typeof fr[it.name] === "string" ? fr[it.name] : it.name;
      }
      return { value, keep: Object.keys(value).length > 0 };
    } catch (e: any) {
      console.error("Noms des composants illisibles", e?.message ?? e);
      return { value: {}, keep: false };
    }
  });
}

/** Composants posés (`leek/get`, cases vides `null`) ou d'un équipement nommé : modèle et nom. */
export function componentsOf(list: unknown, names: Record<string, string>): { template: number; name: string | null }[] {
  return (Array.isArray(list) ? list : []).filter((c: any) => c && Number.isInteger(c.template))
    .map((c: any) => ({ template: c.template as number, name: names[String(c.template)] ?? null }));
}

const ints = (l: unknown): number[] => (Array.isArray(l) ? l : []).filter((x): x is number => Number.isInteger(x));

/** Équipements nommés du compte (`loadout/get-all`) : armes et puces par id d'objet, composants, caractéristiques. */
export function loadoutsOf(payload: any, names: Record<string, string>) {
  const list = Array.isArray(payload?.loadouts) ? payload.loadouts : [];
  return list.filter((l: any) => l && Number.isInteger(l.id)).map((l: any) => ({
    id: l.id as number, name: String(l.name ?? `Équipement ${l.id}`), weapons: ints(l.weapons), chips: ints(l.chips),
    components: componentsOf(l.components, names),
    stats: l.stats && typeof l.stats === "object" && !Array.isArray(l.stats) ? l.stats : {},
  }));
}

/** Combats restants du compte (`garden/get`) ; null si la réponse ne porte pas de nombre. */
export function gardenOf(garden: any): { fights: number; maxFights: number | null } | null {
  if (!garden || typeof garden.fights !== "number") return null;
  return { fights: garden.fights, maxFights: typeof garden.max_fights === "number" ? garden.max_fights : null };
}

const owned = (list: any[] | undefined) => (list ?? []).map((x: any) => ({ id: x.id, template: x.template }));
const stock = (list: any[] | undefined) => (list ?? []).map((x: any) => ({ id: x.id, template: x.template, quantity: x.quantity ?? 1 }));

/**
 * Synchronise un compte : équipe, poireaux et leurs composants (public), puis, avec la session, inventaire, combats restants
 * (`garden/get`) et équipements nommés (`loadout/get-all`). Lève en cas d'échec de la partie publique.
 */
/** Délai entre deux lectures des tournois de l'équipe (`team/get`). */
const TEAM_TOURNAMENTS_MS = 3 * 3600_000;

export async function syncOne(farmerId: number) {
  const db = getFirestore();
  const ref = db.doc(`accounts/${farmerId}`);
  const account = await ref.get();
  const ownerUid = account.get("ownerUid") ?? null;
  const { farmer } = await lwGet<{ farmer: any }>(`farmer/get/${farmerId}`);
  const team = farmer.team ? { id: farmer.team.id, name: farmer.team.name } : null;
  const batch = db.batch();
  if (team) batch.set(db.doc(`teams/${team.id}`), { ...team, syncedAt: FieldValue.serverTimestamp() }, { merge: true });
  // Inventaire : il appartient au fermier et exige une session. Son échec n'annule pas la partie publique.
  // Lu avant les poireaux : la même réponse donne leur capital.
  let inventory: any = null;
  let inventoryError: string | null = null;
  let habs: number | null = null; // habs du fermier (session), pour l'achat dans l'app (J10)
  // Poireaux vus par leur propriétaire : seuls à porter le capital libre (absent de leek/get public).
  let privateLeeks: Record<string, any> | null = null;
  // Mot de passe refusé par Leek Wars : la relecture planifiée ne retente pas ce compte (éviter de le faire bloquer).
  let credentialsRefused = false;
  const names = await componentNames();
  // Combats restants et équipements nommés : lus avec la session ; un échec garde la valeur rangée (journalisé).
  let garden: ReturnType<typeof gardenOf> = null;
  let loadouts: ReturnType<typeof loadoutsOf> | null = null;
  try {
    const self = await lwAuth<{ farmer: any }>(farmerId, "GET", "farmer/get-from-token");
    privateLeeks = self.farmer.leeks ?? {};
    inventory = {
      weapons: stock(self.farmer.weapons), chips: stock(self.farmer.chips), fights: self.farmer.fights ?? null,
      components: stock(self.farmer.components).map((c) => ({ ...c, name: names[String(c.template)] ?? null })),
    };
    habs = typeof self.farmer.habs === "number" ? self.farmer.habs : null;
    // Repli des combats restants : le fermier vu par lui-même porte aussi `fights`.
    garden = gardenOf({ fights: self.farmer.fights });
    await lwAuth<{ garden: any }>(farmerId, "GET", "garden/get").then((g) => { garden = gardenOf(g.garden) ?? garden; })
      .catch((e: any) => console.error(`Potager du fermier ${farmerId} illisible`, e?.message ?? e));
    await lwAuth<any>(farmerId, "GET", "loadout/get-all").then((l) => { loadouts = loadoutsOf(l, names); })
      .catch((e: any) => console.error(`Équipements nommés du fermier ${farmerId} illisibles`, e?.message ?? e));
  } catch (e: any) {
    if (!(e instanceof NoCredentials)) console.error(`Inventaire du fermier ${farmerId} illisible`, e?.message);
    inventoryError = String(e?.message ?? e);
    credentialsRefused = e instanceof CredentialsRefused;
  }
  // Tournois du jeu (éleveur, poireaux, équipe) et historique du tournoi d'IA : voir classicTournaments.ts.
  const tournaments = tournamentRows("farmer", farmerId, String(farmer.name ?? farmerId), farmer.tournaments);
  for (const id of Object.keys(farmer.leeks ?? {})) {
    const leek = await lwGet<any>(`leek/get/${id}`); // réponse non enveloppée, contrairement à farmer/get
    tournaments.push(...tournamentRows("solo", Number(leek.id), String(leek.name ?? id), leek.tournaments));
    const stats: Record<string, number> = {};
    // stats : avec équipement (total_*) ; baseStats : niveau + capital investi, ce que répartit le capital.
    const baseStats: Record<string, number> = {};
    for (const s of STATS) {
      stats[s] = leek[`total_${s}`] ?? leek[s] ?? 0;
      baseStats[s] = leek[s] ?? 0;
    }
    batch.set(db.doc(`leeks/${leek.id}`), {
      id: leek.id, name: leek.name, level: leek.level, talent: leek.talent, capital: privateLeeks?.[id]?.capital ?? null, // null : inconnu (pas de session)
      farmerId, ownerUid, farmerName: farmer.name, teamId: team?.id ?? null, teamName: team?.name ?? null,
      skin: leek.skin ?? null, // numéro de skin (avatar) ; `hat` ignoré
      stats, baseStats, weapons: owned(leek.weapons), chips: owned(leek.chips),
      components: componentsOf(leek.components, names), xp: leek.xp ?? null, upXp: leek.up_xp ?? null,
      maxWeapons: leek.max_weapons, maxChips: leek.max_chips,
      victories: leek.victories, defeats: leek.defeats, draws: leek.draws,
      syncedAt: FieldValue.serverTimestamp(),
    });
  }
  // Équipe : une requête de plus (`team/get`), au plus toutes les `TEAM_TOURNAMENTS_MS` ; ses tournois sont par composition.
  const teamAt = account.get("teamTournamentsAt")?.toMillis?.() ?? 0;
  let teamRead = false;
  if (team && ownerUid && Date.now() - teamAt > TEAM_TOURNAMENTS_MS) {
    try {
      const got = await lwGet<any>(`team/get/${team.id}`).catch(() => lwAuth<any>(farmerId, "GET", `team/get/${team.id}`));
      const t = got?.team ?? got;
      for (const c of Array.isArray(t?.compositions) ? t.compositions.slice(0, 20) : []) {
        if (Number.isInteger(c?.id)) tournaments.push(...tournamentRows("team", c.id, String(c.name ?? c.id), t.tournaments));
      }
      teamRead = true;
    } catch (e: any) {
      console.error(`Tournois de l'équipe ${team.id} illisibles`, e?.message ?? e);
    }
  }
  const aiWeeks = aiHistoryRows(farmer.ai_tournament_history);
  // La synchro passe toutes les 10 minutes : rien n'est réécrit tant que le relevé ne change pas.
  const signature = signatureOf([tournaments.filter((t) => t.kind !== "team"), aiWeeks]);
  const teamSignature = teamRead ? signatureOf(tournaments.filter((t) => t.kind === "team")) : null;
  if (ownerUid) {
    for (const t of tournaments) {
      if (t.kind === "team" ? teamSignature === account.get("teamTournamentsSig") : signature === account.get("tournamentsSig")) continue;
      // merge : garde les combats du tournoi lus pour le lecteur (`classicTournamentFights`).
      batch.set(db.doc(`classicTournaments/${t.kind}-${t.entityId}-${t.tournamentId}`), { ...t, ownerUid, farmerId, farmerName: farmer.name ?? null, readAt: FieldValue.serverTimestamp() }, { merge: true });
    }
    if (signature !== account.get("tournamentsSig")) {
      for (const w of aiWeeks) {
        batch.set(db.doc(`aiTournamentGeneral/${farmerId}-${w.weekId}`), { ...w, ownerUid, farmerId, farmerName: farmer.name ?? null, computed: false, readAt: FieldValue.serverTimestamp() }, { merge: true });
      }
    }
  }
  batch.set(ref, {
    ...(ownerUid ? { tournamentsSig: signature } : {}),
    ...(teamRead ? { teamTournamentsSig: teamSignature, teamTournamentsAt: FieldValue.serverTimestamp() } : {}),
    name: farmer.name, talent: farmer.talent, teamId: team?.id ?? null, teamName: team?.name ?? null,
    ...(inventory ? { inventory, habs, inventoryAt: FieldValue.serverTimestamp() } : {}),
    ...(garden ? { garden, gardenAt: FieldValue.serverTimestamp() } : {}),
    ...(loadouts ? { loadouts } : {}),
    inventoryError, credentialsRefused, syncedAt: FieldValue.serverTimestamp(), lastError: null,
  }, { merge: true });
  await batch.commit();
  if (inventory) {
    await syncMarket(farmerId).catch((e: any) => console.error(`Prix du marché illisibles (fermier ${farmerId})`, e?.message ?? e));
  }
}

/** Synchronise le catalogue puis les comptes de l'appelant. L'échec d'un compte n'arrête pas les autres. */
export const syncAccounts = onCall({ timeoutSeconds: 300, secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const db = getFirestore();
  await syncCatalog();
  const accounts = await db.collection("accounts").where("ownerUid", "==", uid).get();
  const result = { ok: 0, failed: [] as string[] };
  for (const acc of accounts.docs) {
    const farmerId = acc.get("farmerId");
    try {
      await syncOne(farmerId);
      result.ok++;
    } catch (e: any) {
      console.error(`Synchro du fermier ${farmerId} échouée`, e);
      await acc.ref.set({ lastError: String(e?.message ?? e), lastErrorAt: FieldValue.serverTimestamp() }, { merge: true });
      result.failed.push(acc.get("name") ?? String(farmerId));
    }
  }
  return result;
});

const LW_ERRORS: Record<string, string> = {
  not_your_weapon: "Cette arme n'appartient pas à ce compte.",
  not_your_chip: "Cette puce n'appartient pas à ce compte.",
  no_such_leek: "Poireau introuvable.",
  too_many_weapons: "Plus d'emplacement d'arme libre.",
  too_many_chips: "Plus d'emplacement de puce libre.",
  level_too_low: "Niveau du poireau insuffisant pour cet objet.",
  weapon_already_equipped: "Cette arme est déjà équipée.",
  chip_already_equipped: "Cette puce est déjà équipée.",
};

/** Erreur rendue à l'app pour un échec d'appel à Leek Wars. */
function lwHttpsError(e: any): HttpsError {
  if (e instanceof LwError) {
    return new HttpsError("failed-precondition", LW_ERRORS[e.code] ?? `Leek Wars refuse : ${e.code}`, { reason: "leekwars", code: e.code });
  }
  if (e instanceof NoCredentials) return new HttpsError("failed-precondition", e.message);
  if (e instanceof HttpsError) return e;
  return new HttpsError("unavailable", String(e?.message ?? e));
}

/** Ajoute (`itemId` : pile d'inventaire) ou retire (`itemId` : objet porté) une arme ou une puce ; lève l'erreur brute. */
async function lwEquip(farmerId: number, kind: Kind, op: "add" | "remove", leekId: number, itemId: number) {
  const body = op === "add" ? { leek_id: leekId, [`${kind}_id`]: itemId } : { [`${kind}_id`]: itemId };
  await lwAuth(farmerId, op === "add" ? "POST" : "DELETE", `leek/${op}-${kind}`, body);
}

/**
 * Équipe ou retire une arme ou une puce. `itemId` : id de la pile d'inventaire (ajout) ou de l'objet porté (retrait).
 * Vérifie ce qui peut l'être avant l'appel (propriété, niveau, emplacements), laisse Leek Wars trancher le reste,
 * puis resynchronise le compte.
 */
export const equip = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const leekId = Number(req.data?.leekId);
  const kind = req.data?.kind;
  const op = req.data?.op;
  const itemId = Number(req.data?.itemId);
  if (!["weapon", "chip"].includes(kind) || !["add", "remove"].includes(op) || !Number.isInteger(leekId) || !Number.isInteger(itemId)) {
    throw new HttpsError("invalid-argument", "Requête d'équipement invalide.");
  }
  await equipQuota(uid);
  const db = getFirestore();
  const leek = await ownedDoc(`leeks/${leekId}`, uid, "Poireau inconnu : lance une synchro.");
  const farmerId = leek.farmerId as number;
  const list = kind === "weapon" ? "weapons" : "chips";

  if (op === "add") {
    const account = (await db.doc(`accounts/${farmerId}`).get()).data();
    const pile = (account?.inventory?.[list] ?? []).find((x: any) => x.id === itemId);
    if (!pile) throw new HttpsError("failed-precondition", "Objet absent de l'inventaire du compte : lance une synchro.");
    const catalog = (await db.doc("meta/catalog").get()).get("items") ?? {};
    const level = catalog[`${kind}_${pile.template}`]?.level;
    if (typeof level === "number" && level > leek.level) {
      throw new HttpsError("failed-precondition", `Niveau ${level} requis, le poireau est niveau ${leek.level}.`);
    }
    const max = kind === "weapon" ? leek.maxWeapons : leek.maxChips;
    if (typeof max === "number" && (leek[list] ?? []).length >= max) {
      throw new HttpsError("failed-precondition", `Les ${max} emplacements sont pris : retire d'abord un objet.`);
    }
  } else if (!(leek[list] ?? []).some((x: any) => x.id === itemId)) {
    throw new HttpsError("failed-precondition", "Cet objet n'est plus équipé : lance une synchro.");
  }

  try {
    await lwEquip(farmerId, kind, op, leekId, itemId);
  } catch (e: any) {
    throw lwHttpsError(e);
  }
  await syncOne(farmerId);
  return { ok: true };
});

const ENTRY_KEYS = ["leekId", "kind", "item", "replaces"];
const positiveInt = (v: unknown): v is number => typeof v === "number" && Number.isInteger(v) && v > 0;

/** Ré-équipe un objet retiré : il est revenu dans l'inventaire, relu sur Leek Wars pour connaître sa pile. */
async function reequip(farmerId: number, kind: Kind, leekId: number, template: number) {
  const self = await lwAuth<{ farmer: any }>(farmerId, "GET", "farmer/get-from-token");
  const pile = stock(self.farmer?.[kind === "weapon" ? "weapons" : "chips"]).find((x) => x.template === template && x.quantity > 0);
  if (!pile) throw new Error("objet retiré introuvable dans l'inventaire");
  await lwEquip(farmerId, kind, "add", leekId, pile.id);
}

/**
 * Équipe l'objet d'une cible de recommandation, désigné par son id de modèle (`item`), en retirant au besoin l'objet
 * porté de modèle `replaces`. Synchro préalable seulement si l'objet manque à l'inventaire rangé (vient d'être acheté).
 * Retire puis ajoute ; si l'ajout échoue, ré-équipe l'objet retiré. Une synchro à la fin.
 * Entrée : `{leekId, kind: "weapon"|"chip", item, replaces?}`. Réponse : `{ok, equipped, removed, alreadyEquipped?}`.
 * Refus prévus : `failed-precondition` avec `details.reason` (`EquipReason`, `add-failed`, `leekwars`).
 */
export const equipTarget = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const d = req.data;
  const replaces = d?.replaces ?? null;
  if (
    !d || typeof d !== "object" || Array.isArray(d) || Object.keys(d).some((k) => !ENTRY_KEYS.includes(k)) ||
    !positiveInt(d.leekId) || (d.kind !== "weapon" && d.kind !== "chip") || !positiveInt(d.item) ||
    (replaces !== null && (!positiveInt(replaces) || replaces === d.item))
  ) {
    throw new HttpsError("invalid-argument", "Requête d'équipement invalide.");
  }
  await equipQuota(uid);
  const leekId: number = d.leekId;
  const kind: Kind = d.kind;
  const item: number = d.item;
  const db = getFirestore();
  const catalog = (await db.doc("meta/catalog").get()).get("items") ?? {};
  const resolve = async () => {
    const leek = await ownedDoc(`leeks/${leekId}`, uid, "Poireau inconnu : lance une synchro.");
    const account = (await db.doc(`accounts/${leek.farmerId}`).get()).data();
    return { farmerId: leek.farmerId as number, plan: planEquip(kind, item, replaces, leek as EquipLeek, account?.inventory, catalog) };
  };

  let { farmerId, plan } = await resolve();
  if (plan.status === "error" && plan.reason === "not-in-inventory") {
    try {
      await syncOne(farmerId);
    } catch (e: any) {
      throw lwHttpsError(e);
    }
    ({ farmerId, plan } = await resolve());
  }
  if (plan.status === "already") return { ok: true, equipped: plan.name, removed: null, alreadyEquipped: true };
  if (plan.status === "error") throw new HttpsError("failed-precondition", plan.message, { reason: plan.reason });

  const { add, remove } = plan;
  if (remove) {
    try {
      await lwEquip(farmerId, kind, "remove", leekId, remove.id);
    } catch (e: any) {
      throw lwHttpsError(e);
    }
  }
  try {
    await lwEquip(farmerId, kind, "add", leekId, add.pileId);
  } catch (e: any) {
    const cause = lwHttpsError(e).message;
    let restored: boolean | null = null;
    let after = "";
    if (remove) {
      try {
        await reequip(farmerId, kind, leekId, remove.template);
        restored = true;
        after = ` ${remove.name} a été ré-équipé.`;
      } catch (r: any) {
        console.error(`Ré-équipement de ${remove.name} (poireau ${leekId}) échoué`, r?.message ?? r);
        restored = false;
        after = ` ${remove.name} a été retiré et n'a pas pu être ré-équipé (${lwHttpsError(r).message}) : équipe-le à la main.`;
      }
      await syncOne(farmerId).catch((s: any) => console.error(`Synchro du fermier ${farmerId} échouée`, s?.message ?? s));
    }
    throw new HttpsError("failed-precondition", `${add.name} n'a pas pu être équipé : ${cause}${after}`, { reason: "add-failed", restored });
  }
  await syncOne(farmerId);
  return { ok: true, equipped: add.name, removed: remove?.name ?? null };
});

/**
 * Répartit du capital libre d'un poireau de l'appelant. `bonuses` : gain voulu par caractéristique (et non points de
 * capital), format de `leek/spend-capital` relevé dans le front officiel. Irréversible ; Leek Wars refuse si le
 * capital ne suffit pas. Puis resynchronise le compte.
 */
export const spendCapital = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const leekId = Number(req.data?.leekId);
  const raw = req.data?.bonuses;
  if (!Number.isInteger(leekId) || leekId <= 0 || typeof raw !== "object" || raw === null || Array.isArray(raw)) {
    throw new HttpsError("invalid-argument", "Répartition invalide.");
  }
  const bonuses: Record<string, number> = {};
  for (const [k, v] of Object.entries(raw)) {
    if (!STATS.includes(k) || !Number.isInteger(v) || (v as number) < 0 || (v as number) > 100000) {
      throw new HttpsError("invalid-argument", "Répartition invalide.");
    }
  }
  for (const s of STATS) bonuses[s] = (raw as Record<string, number>)[s] ?? 0;
  if (!Object.values(bonuses).some((v) => v > 0)) throw new HttpsError("invalid-argument", "Rien à répartir.");
  const leek = await ownedDoc(`leeks/${leekId}`, uid, "Poireau inconnu : lance une synchro.");
  const farmerId = leek.farmerId as number;
  try {
    await lwAuth(farmerId, "POST", "leek/spend-capital", { leek_id: leekId, characteristics: JSON.stringify(bonuses) });
  } catch (e: any) {
    throw lwHttpsError(e);
  }
  await syncOne(farmerId);
  return { ok: true };
});

/** Délai après lequel un compte est relu à l'ouverture de l'app ou d'une fiche (Leek Wars ne prévient pas des changements). */
export const STALE_MS = 5 * 60 * 1000;

/** Vrai si le compte n'a pas été lu depuis `STALE_MS` (jamais lu : vrai). */
export function isStale(syncedAt: { toMillis(): number } | null | undefined, now = Date.now()): boolean {
  return !syncedAt || now - syncedAt.toMillis() >= STALE_MS;
}

/** Une relecture du compte en cours depuis moins de ce délai bloque une autre relecture (appels simultanés). */
const SYNC_LOCK_MS = 2 * 60 * 1000;

/** Prend le verrou de relecture du compte ; faux si une relecture est déjà en cours. */
async function claimSync(ref: FirebaseFirestore.DocumentReference): Promise<boolean> {
  return getFirestore().runTransaction(async (t) => {
    const at = Number((await t.get(ref)).get("syncingAt") ?? 0);
    if (Date.now() - at < SYNC_LOCK_MS) return false;
    t.set(ref, { syncingAt: Date.now() }, { merge: true });
    return true;
  });
}

/** Relit un compte (un à la fois) ; un échec est rangé sur le compte, jamais levé. */
async function syncQuietly(ref: FirebaseFirestore.DocumentReference, farmerId: number): Promise<boolean> {
  if (!(await claimSync(ref))) return false;
  try {
    await syncOne(farmerId);
    return true;
  } catch (e: any) {
    console.error(`Synchro du fermier ${farmerId} échouée`, e?.message ?? e);
    await ref.set({ lastError: String(e?.message ?? e), lastErrorAt: FieldValue.serverTimestamp() }, { merge: true });
    return false;
  }
}

/**
 * Relit les comptes de l'appelant pas lus depuis 5 minutes (tous, ou celui du poireau `leekId`) : appelé à l'ouverture de
 * l'app et de la fiche d'un poireau, pour voir un changement fait sur le site de Leek Wars.
 */
export const syncIfStale = onCall({ timeoutSeconds: 120, secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const db = getFirestore();
  // Fiche d'un poireau : son compte seulement (poireau de l'appelant).
  const leekId = req.data?.leekId == null ? null : Number(req.data.leekId);
  const leek = leekId != null && Number.isInteger(leekId) ? (await db.doc(`leeks/${leekId}`).get()).data() : null;
  const only = leek?.ownerUid === uid ? Number(leek.farmerId) : null;
  if (leekId != null && only == null) return { synced: 0 };
  const docs = only != null
    ? [await db.doc(`accounts/${only}`).get()].filter((d) => d.exists && d.get("ownerUid") === uid)
    : (await db.collection("accounts").where("ownerUid", "==", uid).get()).docs;
  let synced = 0;
  for (const d of docs) {
    if (!isStale(d.get("syncedAt"))) continue;
    if (await syncQuietly(d.ref, Number(d.get("farmerId") ?? d.id))) synced++;
  }
  return { synced };
});

/** Toutes les 10 minutes : relève les combats terminés lancés depuis l'app, puis relit tous les comptes suivis. */
export const syncAllAccounts = onSchedule(
  { schedule: "every 10 minutes", secrets: [ACCOUNTS_KEY], timeoutSeconds: 300, retryCount: 0 },
  async () => {
    const db = getFirestore();
    // Combats lancés depuis l'app et terminés : relevés même app fermée (2 min au plus sur les 5 du passage).
    const pending = await db.collection("fights").where("status", "==", "pending").select("ownerUid").get();
    const owners = [...new Set(pending.docs.map((d) => d.get("ownerUid")).filter((u): u is string => typeof u === "string"))];
    const until = Date.now() + 120_000;
    for (const uid of owners) {
      if (Date.now() > until) break;
      await refreshPending(uid, until).catch((e: any) => console.error(`Combats en attente de ${uid} non relevés`, e?.message ?? e));
    }
    const accounts = await db.collection("accounts").get();
    for (const d of accounts.docs) {
      // Sans propriétaire, ou mot de passe refusé : pas de connexion répétée (la synchro manuelle le retente).
      if (!d.get("ownerUid") || d.get("credentialsRefused") === true) continue;
      await syncQuietly(d.ref, Number(d.get("farmerId") ?? d.id));
    }
  },
);
