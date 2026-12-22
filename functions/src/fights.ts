import { onCall, HttpsError } from "firebase-functions/v2/https";
import { deployingMessage } from "./deployLock";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { lwGet } from "./leekwars";
import { lwAuth, LwError, NoCredentials, CredentialsRefused } from "./session";
import { ACCOUNTS_KEY } from "./crypto";
import { requireMember, ownedDoc } from "./access";
import { loadCostOf, safeIndicators } from "./analysis";
import type { CostOf } from "./indicators";
import { saveFightRaw } from "./rawStore";
import { fightVersion, publicationsOf, Publication } from "./archive";
import { farmerTalentsOf } from "./fightSet";


/** Erreur lisible pour l'app : refus de Leek Wars traduit, compte sans identifiants, panne. Partagé avec les combats de test. */
export function toHttps(e: any): HttpsError {
  if (e instanceof HttpsError) return e;
  if (e instanceof LwError) return new HttpsError("failed-precondition", LW_ERRORS[fightCode(e.code)] ?? `Leek Wars refuse : ${e.code}`);
  if (e instanceof NoCredentials) return new HttpsError("failed-precondition", e.message);
  return new HttpsError("unavailable", String(e?.message ?? e));
}

/** Code de refus sans ses préfixes : Leek Wars rend `error_fight_x`, `fight_x` ou `x` selon l'appel. */
export const fightCode = (code: string) => code.replace(/^error_/, "").replace(/^fight_/, "");

const GENERATING = "already_has_fight_in_generation";

/** Refus passager : le combat précédent est encore en génération, le lancement suivant passe après une courte attente. */
export const stillGenerating = (e: any) => e instanceof LwError && fightCode(e.code) === GENERATING;

/**
 * Adversaire proposé puis refusé par Leek Wars. Relevé le 11 déc. 2026 sur un poireau de niveau 1 : environ 9 refus sur 10,
 * sans lien avec l'adversaire (le même, refusé deux fois, passe à la troisième) ; rien dans sa fiche ne l'annonce.
 */
export const targetGone = (e: any) => e instanceof LwError && ["target_not_in_garden", "enemy_not_in_arena"].includes(fightCode(e.code));

// Refus « plus dans le potager » tolérés pour un même combat avant d'arrêter le lot.
const MAX_REFUSED = 60;

const LW_ERRORS: Record<string, string> = {
  target_not_in_garden: "Leek Wars refuse ses propres adversaires (« plus dans le potager ») malgré plusieurs essais : relance, les combats restants partiront.",
  enemy_not_in_arena: "Leek Wars refuse ses propres adversaires (« plus dans le potager ») malgré plusieurs essais : relance, les combats restants partiront.",
  [GENERATING]: "Le combat précédent est encore en génération sur Leek Wars : relance dans un instant.",
  not_enough_fights: "Plus de combats disponibles aujourd'hui sur ce compte.",
  enemy_not_valid_ai: "L'IA de cet adversaire n'est pas valide.",
  no_such_enemy: "Cet adversaire n'existe plus.",
  no_such_leek: "Poireau introuvable.",
  not_your_leek: "Leek Wars ne reconnaît pas ce poireau comme le tien.",
  opponent_is_your_leek: "Leek Wars refuse un combat contre un de tes poireaux.",
  opponent_is_your_account: "Leek Wars refuse un combat contre un autre de tes comptes.",
  composition_no_fights: "Cette composition n'a plus de combats.",
  team_disabled: "Combats d'équipe désactivés sur ce compte.",
  farmer_disabled: "Combats de fermier désactivés sur ce compte.",
};

// Attente entre deux essais quand le combat précédent est encore en génération, nombre de combats d'un lot et durée totale
// laissée au lot (sous le délai de la Function, 300 s, et sous celui que l'app accorde à `startFights`, 310 s dans
// `lib/features/combats/combats_page.dart`).
const GENERATING_WAIT_MS = 2000;
export const MAX_FIGHTS = 50;
const BATCH_BUDGET_MS = 280_000;

const leekOf = (leekId: number, uid: string) => ownedDoc(`leeks/${leekId}`, uid, "Poireau inconnu : lance une synchro.");

export type Kind = "solo" | "farmer" | "team";

/** Compositions d'équipe du compte, lues dans le potager (`my_compositions`). */
function compositionsOf(garden: any) {
  const list = garden.my_compositions ?? garden.compositions ?? [];
  if (!Array.isArray(list)) return [];
  return list.map((c: any) => ({
    id: c.id, name: c.name ?? `Composition ${c.id}`, fights: c.fights ?? null,
    leeks: (c.leeks ?? []).map((l: any) => l.name).filter(Boolean),
  }));
}

/** Combats restants, combats fermier et d'équipe possibles, compositions d'équipe du compte. */
export const gardenStatus = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const farmerId = Number(req.data?.farmerId);
  await ownedDoc(`accounts/${farmerId}`, uid, "Compte inconnu.");
  try {
    const { garden } = await lwAuth<{ garden: any }>(farmerId, "GET", "garden/get");
    const compositions = compositionsOf(garden);
    if (garden.team_enabled && !compositions.length) console.error("Potager sans composition lisible ; clés :", Object.keys(garden).join(","));
    return {
      fights: garden.fights, maxFights: garden.max_fights,
      farmerEnabled: garden.farmer_enabled === true, teamEnabled: garden.team_enabled === true, compositions,
    };
  } catch (e) {
    throw toHttps(e);
  }
});

/**
 * Cible d'un combat, vérifiée côté serveur : un poireau (solo), le compte (fermier) ou une composition du compte
 * (équipe). Rend le fermier qui lance le combat et son libellé. Partagé avec les combats de test (`testFights.ts`).
 */
export async function targetOf(uid: string, data: any): Promise<{ kind: Kind; farmerId: number; leek: any; compositionId: number | null; label: string }> {
  const kind: Kind = ["farmer", "team"].includes(data?.kind) ? data.kind : "solo";
  if (kind === "solo") {
    const leek = await leekOf(Number(data?.leekId), uid);
    return { kind, farmerId: leek.farmerId, leek, compositionId: null, label: leek.name };
  }
  const farmerId = Number(data?.farmerId);
  const account = await ownedDoc(`accounts/${farmerId}`, uid, "Compte inconnu.");
  if (kind === "farmer") return { kind, farmerId, leek: null, compositionId: null, label: `${account.name} (fermier)` };
  const compositionId = Number(data?.compositionId);
  const { garden } = await lwAuth<{ garden: any }>(farmerId, "GET", "garden/get");
  const comp = compositionsOf(garden).find((c: any) => c.id === compositionId);
  if (!comp) throw new HttpsError("not-found", "Composition inconnue pour ce compte.");
  return { kind, farmerId, leek: null, compositionId, label: `${comp.name} (équipe)` };
}

/** Nos poireaux, nos comptes et nos équipes (tous les comptes de l'appelant) : jamais pris pour adversaires. */
export type Ours = { leeks: Set<number>; farmers: Set<number>; teams: Set<number> };

/**
 * Adversaires proposés sans les nôtres : en solo, nos poireaux (des deux comptes) ; en fermier, nos comptes ; en équipe, une
 * composition de nos équipes ou de nos comptes. Le tirage au hasard se fait sur le reste.
 */
export function withoutOurs(opponents: any[], kind: Kind, ours: Ours): any[] {
  const has = (set: Set<number>, v: unknown) => v != null && set.has(Number(v));
  return (opponents ?? []).filter((o) => {
    if (!o) return false;
    if (kind === "solo") return !has(ours.leeks, o.id) && !has(ours.farmers, o.farmer ?? o.farmer_id);
    if (kind === "farmer") return !has(ours.farmers, o.id);
    return !has(ours.teams, o.team_id ?? o.team) && !has(ours.farmers, o.farmer ?? o.farmer_id);
  });
}

async function oursOf(uid: string): Promise<Ours> {
  const db = getFirestore();
  const [leeks, accounts] = await Promise.all([
    db.collection("leeks").where("ownerUid", "==", uid).select().get(),
    db.collection("accounts").where("ownerUid", "==", uid).select("farmerId", "teamId").get(),
  ]);
  return {
    leeks: new Set(leeks.docs.map((d) => Number(d.id))),
    farmers: new Set(accounts.docs.map((d) => Number(d.get("farmerId") ?? d.id))),
    teams: new Set(accounts.docs.map((d) => Number(d.get("teamId"))).filter((n) => Number.isInteger(n) && n > 0)),
  };
}

async function opponentsOf(t: Awaited<ReturnType<typeof targetOf>>, ours: Ours): Promise<any[]> {
  const path = t.kind === "solo" ? `garden/get-leek-opponents/${t.leek.id}`
    : t.kind === "farmer" ? "garden/get-farmer-opponents"
    : `garden/get-composition-opponents/${t.compositionId}`;
  const { opponents } = await lwAuth<{ opponents: any[] }>(t.farmerId, "GET", path);
  return withoutOurs(opponents ?? [], t.kind, ours);
}

/** Adversaires proposés par Leek Wars, sans les nôtres : pour un poireau, le compte (fermier) ou une composition (équipe). */
export const fightOpponents = onCall({ secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  try {
    const t = await targetOf(uid, req.data);
    return (await opponentsOf(t, await oursOf(uid))).map((o) => ({
      id: o.id, name: o.team_name ? `${o.team_name} · ${o.name}` : o.name,
      level: o.level ?? o.total_level ?? null, talent: o.talent, leekCount: o.leek_count ?? null,
    }));
  } catch (e) {
    throw toHttps(e);
  }
});

/**
 * Lance `count` combats (1 à 50) en solo, fermier ou équipe. Avec `targetId`, contre cet adversaire (count = 1) ;
 * sinon, à chaque combat, un adversaire tiré au hasard parmi ceux proposés, nos propres poireaux et comptes écartés
 * (`withoutOurs`). S'arrête au premier refus, sauf « combat
 * en génération » (refus passager de Leek Wars entre deux lancements rapprochés) : nouvel essai après une courte attente,
 * et sauf adversaire que Leek Wars refuse (« plus dans le potager », refus aléatoire) : nouvel essai, 60 au plus par combat.
 * Quand le temps du lot est écoulé, rend les combats déjà lancés et dit combien restent.
 */
export const startFights = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 300 }, async (req) => {
  const uid = await requireMember(req);
  let t: Awaited<ReturnType<typeof targetOf>>;
  try {
    t = await targetOf(uid, req.data);
  } catch (e) {
    throw toHttps(e);
  }
  const busy = await deployingMessage(t.farmerId);
  if (busy) throw new HttpsError("failed-precondition", busy);
  const targetId = req.data?.targetId == null ? null : Number(req.data.targetId);
  const count = targetId != null ? 1 : Math.min(MAX_FIGHTS, Math.max(1, Number(req.data?.count) || 1));
  const db = getFirestore();
  const ours = await oursOf(uid);
  if (targetId != null && withoutOurs([{ id: targetId }], t.kind, ours).length === 0) {
    throw new HttpsError("failed-precondition", "Cet adversaire est l'un de tes poireaux ou de tes comptes.");
  }
  const started: number[] = [];
  let stoppedBy: string | null = null;
  const deadline = Date.now() + BATCH_BUDGET_MS;
  for (let i = 0; i < count; i++) {
    if (Date.now() >= deadline) {
      stoppedBy = `temps écoulé, ${count - i} combat(s) non lancé(s) : relance-les`;
      break;
    }
    try {
      // Adversaires proposés, relus une fois par combat. Refus « plus dans le potager » : Leek Wars retire une poignée
      // d'adversaires au hasard à chaque lancement, donc un adversaire refusé peut passer à l'essai suivant.
      const opponents = targetId == null ? await opponentsOf(t, ours) : [];
      if (targetId == null && !opponents.length) throw new HttpsError("failed-precondition", "Aucun adversaire proposé hors de tes propres poireaux.");
      let res: any;
      for (let refused = 0; ; ) {
        const target = targetId ?? (opponents[Math.floor(Math.random() * opponents.length)].id as number);
        const [path, body] = t.kind === "solo" ? ["garden/start-solo-fight", { leek_id: t.leek.id, target_id: target }]
          : t.kind === "farmer" ? ["garden/start-farmer-fight", { target_id: target }]
          : ["garden/start-team-fight", { composition_id: t.compositionId, target_id: target }];
        try {
          res = await lwAuth(t.farmerId, "POST", path, body);
          break;
        } catch (e) {
          if (stillGenerating(e) && Date.now() + GENERATING_WAIT_MS < deadline) {
            await new Promise((r) => setTimeout(r, GENERATING_WAIT_MS));
          } else if (targetGone(e) && ++refused < MAX_REFUSED && Date.now() < deadline) {
            continue;
          } else {
            throw e;
          }
        }
      }
      const fightId = Number(res?.fight ?? res?.fight_id ?? res?.id);
      if (!Number.isInteger(fightId)) throw new HttpsError("internal", "Réponse inattendue de Leek Wars au lancement.");
      await db.doc(`fights/${fightId}`).set({
        id: fightId, ownerUid: uid, farmerId: t.farmerId, leekId: t.leek?.id ?? null, leekName: t.label, kind: t.kind,
        compositionId: t.compositionId, status: "pending", launchedAt: FieldValue.serverTimestamp(), source: "app",
      });
      started.push(fightId);
    } catch (e: any) {
      stoppedBy = toHttps(e).message;
      console.error(`Lancement de combat ${t.kind} pour ${t.label} arrêté`, stoppedBy);
      break;
    }
  }
  if (!started.length && stoppedBy) throw new HttpsError("failed-precondition", stoppedBy);
  return { started, stoppedBy };
});

const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);

/** Gains d'un poireau lus dans le rapport de fin de combat ; tout à null quand le rapport ne le porte pas. */
export type XpGain = { xp: number | null; talentBonus: number | null; talentGain: number | null; dead: boolean | null; xpLocked: boolean | null };
const NO_XP: XpGain = { xp: null, talentBonus: null, talentGain: null, dead: null, xpLocked: null };

/**
 * Gains par poireau (clé : id, et nom en secours), lus dans le rapport que Leek Wars calcule après le combat : XP gagnée (`xp`),
 * bonus de talent en % appliqué à cette XP (`tb`, celui du fermier en combat d'éleveur), talent gagné ou perdu, mort, XP bloquée.
 * Rien de tout cela n'est lisible par l'IA pendant le combat (ni dans `afterFight`) : seul le rapport le donne.
 */
export function xpByLeek(f: any): Map<number | string, XpGain> {
  const out = new Map<number | string, XpGain>();
  for (const n of [1, 2]) {
    for (const l of f?.report?.[`leeks${n}`] ?? []) {
      const g: XpGain = {
        xp: num(l.xp), talentBonus: num(l.tb), talentGain: num(l.talent_gain),
        dead: typeof l.dead === "boolean" ? l.dead : null, xpLocked: typeof l.xp_locked === "boolean" ? l.xp_locked : null,
      };
      if (l.id != null) out.set(l.id, g);
      if (l.name != null && !out.has(l.name)) out.set(l.name, g);
    }
  }
  return out;
}

/** Camp d'un résumé déjà rangé (`us` ou `them`) complété des gains du rapport : reprise des combats rangés avant ces champs. */
export function withXp(side: any[], f: any): any[] {
  const gains = xpByLeek(f);
  return (side ?? []).map((l: any) => ({ ...l, ...(gains.get(l.id) ?? gains.get(l.name) ?? NO_XP) }));
}

/** Résumé d'un combat du point de vue de nos comptes. Exporté pour l'import de l'historique (J5). */
export function summarizeFight(f: any, ourFarmers: Set<number>) {
  const sideOf = (n: 1 | 2) => Object.keys(f[`farmers${n}`] ?? {}).some((id) => ourFarmers.has(Number(id)));
  const our: 1 | 2 | null = sideOf(1) ? 1 : sideOf(2) ? 2 : null;
  const other = our === 1 ? 2 : 1;
  const before = (n: number) => new Map((f.report?.[`leeks${n}`] ?? []).map((l: any) => [l.id ?? l.name, l.talent]));
  const gains = xpByLeek(f);
  // data.leeks : ids d'entités du combat (0, 1…), pas ids de poireaux ; on apparie par nom (hors invocations).
  const atFight = new Map((f.data?.leeks ?? []).filter((l: any) => !l.summon).map((l: any) => [l.name, l]));
  const side = (n: number) => (f[`leeks${n}`] ?? []).map((l: any) => {
    const d: any = atFight.get(l.name) ?? {};
    const b = before(n);
    return {
      id: l.id, name: l.name, level: l.level, farmerId: l.farmer ?? null,
      talent: b.get(l.id) ?? b.get(l.name) ?? l.talent ?? null,
      ...(gains.get(l.id) ?? gains.get(l.name) ?? NO_XP),
      stats: d.life == null ? null : { life: d.life, strength: d.strength, wisdom: d.wisdom, agility: d.agility, resistance: d.resistance,
        science: d.science, magic: d.magic, frequency: d.frequency, tp: d.tp, mp: d.mp },
      equipment: d.equipment ? { weapons: d.equipment.weapons ?? [], chips: d.equipment.chips ?? [] } : null,
    };
  });
  const result = f.winner === 0 ? "draw" : our == null ? null : f.winner === our ? "win" : "loss";
  return {
    id: f.id, date: f.date, type: f.type, context: f.context, winner: f.winner, duration: f.report?.duration ?? null,
    // Graine du combat : un combat solo se rejoue en défi à l'identique (`replay.ts`).
    seed: Number.isInteger(f.seed) ? f.seed : null,
    // Multiplicateur d'XP du combat (1 au potager, 2 à 10 selon le tour en tournoi) ; null sans rapport.
    xpBonus: num(f.report?.bonus),
    result, us: our ? side(our) : [], them: our ? side(other) : [],
    usNames: our ? side(our).map((l: any) => l.name) : [], // historique d'un poireau (requête array-contains)
    // Combat fermier : talent des fermiers avant le combat (classé ; null en défi), base du score attendu (`fightSet.tally`).
    ...(f.type === 1 ? farmerTalentsOf(f, our) : {}),
  };
}

/** Met à jour les combats lancés par l'appelant et pas encore terminés ; avec `fightId`, ce seul combat (suivi d'un rejeu). */
export const refreshFights = onCall({ timeoutSeconds: 120, secrets: [ACCOUNTS_KEY] }, async (req) => {
  const uid = await requireMember(req);
  const raw = req.data?.fightId;
  const fightId = raw == null ? undefined : Number(raw);
  if (fightId !== undefined && (!Number.isInteger(fightId) || fightId <= 0)) throw new HttpsError("invalid-argument", "Combat inconnu.");
  // Tranche de 40 s : l'app rappelle tant qu'il reste des combats en attente (jamais de dépassement du délai).
  return refreshPending(uid, Date.now() + 40_000, undefined, fightId);
});

/** Combats en attente relus par appel, les plus anciens d'abord. */
const PENDING_BATCH = 30;

/**
 * Refus du détail public qui justifie un nouvel essai avec la session du compte : un code 4xx (409 fight_with_secret_trophy),
 * sauf 429 (trop de requêtes : une connexion de plus n'y change rien). Panne (5xx, réseau) : pas d'essai.
 */
export const retryWithSession = (message: string): boolean => {
  const m = /HTTP (4\d\d)\b/.exec(message);
  return m != null && m[1] !== "429";
};

/** Compte dont Leek Wars refuse le mot de passe (marque de l'archivage ou de la synchro) : aucune connexion tentée. */
export const credentialsMarked = (acc: { credentialsRefusedAt?: unknown; credentialsRefused?: unknown }): boolean =>
  acc.credentialsRefusedAt != null || acc.credentialsRefused === true;

/**
 * `more` d'une tranche de combats en attente : coupée par le délai (`listed < size`), ou pleine et au moins un combat sorti
 * de l'attente pendant ce passage (`settled` : rangé ou abandonné), ce qui laisse de la place à ceux d'après. Une tranche
 * pleine de combats encore en cours ne rend pas `more` : l'app ne rappelle pas en boucle.
 */
export const pendingMore = (listed: number, size: number, settled: number, batch = PENDING_BATCH): boolean =>
  listed < size || (size >= batch && settled > 0);

/**
 * Relève les combats lancés depuis l'app par `uid` (ceux du compte `farmerId` seulement, ou le seul combat `fightId`, s'ils
 * sont donnés) et terminés sur Leek Wars, les plus anciens d'abord, jusqu'à `deadline` (ms). Rend : `done` rangés, `pending` encore en attente, `listed`
 * relus, `running` pas encore terminés. Appelé par l'app (refreshFights, syncFights) et toutes les 10 minutes par le serveur.
 */
export async function refreshPending(uid: string, deadline: number, farmerId?: number, fightId?: number) {
  const db = getFirestore();
  const pending = { docs: [] as FirebaseFirestore.DocumentSnapshot[], size: 0 };
  if (fightId != null) {
    // Un seul combat, s'il est à l'appelant et encore en attente.
    const one = await db.doc(`fights/${fightId}`).get();
    if (one.get("ownerUid") === uid && one.get("status") === "pending") pending.docs.push(one);
  } else {
    let q: FirebaseFirestore.Query = db.collection("fights").where("ownerUid", "==", uid);
    if (farmerId != null) q = q.where("farmerId", "==", farmerId);
    pending.docs = (await q.where("status", "==", "pending").orderBy("launchedAt", "asc").limit(PENDING_BATCH).get()).docs;
  }
  pending.size = pending.docs.length;
  if (!pending.size) return { done: 0, pending: 0, listed: 0, running: 0, more: false };
  const mine = await db.collection("accounts").where("ownerUid", "==", uid).get();
  const ourFarmers = new Set(mine.docs.map((d) => d.get("farmerId") as number));
  // Comptes sans session possible : mot de passe refusé (marqué) ou refusé / absent pendant cette tranche. Pas de repli pour eux.
  const noSession = new Set(mine.docs.filter((d) => credentialsMarked(d.data())).map((d) => Number(d.get("farmerId"))));
  let done = 0;
  let dropped = 0;
  let listed = 0;
  let running = 0;
  let costOf: CostOf | null = null;
  // Version du combat dès sa fin : la dernière publication du compte avant le combat ; l'archivage la confirme ensuite
  // par la ligne « Version : » du journal (repairVersions revoit les versions tirées d'une publication pendant 2 jours).
  const names = new Map(mine.docs.map((d) => [Number(d.get("farmerId")), String(d.get("name") ?? "")]));
  let pubs: Publication[] | null = null;
  for (const doc of pending.docs) {
    if (Date.now() > deadline) break;
    listed++;
    // Combat jamais terminé ou introuvable une heure après son lancement : sorti de l'attente (sinon relu sans fin).
    const launched = doc.get("launchedAt")?.toMillis?.() ?? 0;
    const expired = launched > 0 && Date.now() - launched > 3600_000;
    const fid = Number(doc.get("farmerId"));
    try {
      const f = await lwGet<any>(`fight/get/${doc.id}`)
        .catch((e: any) => {
          // Sans session, Leek Wars refuse certains combats (409 fight_with_secret_trophy) : nouvel essai avec celle du
          // compte du combat (un compte de l'appelant), comme l'archivage et l'analyse (`retryWithSession`).
          if (!ourFarmers.has(fid) || noSession.has(fid) || !retryWithSession(String(e?.message))) throw e;
          console.warn(`Combat ${doc.id} : détail public refusé, essai avec la session du compte`, e?.message ?? e);
          return lwAuth<any>(fid, "GET", `fight/get/${doc.id}`, undefined, { relogin: false }).catch(async (a: any) => {
            // Identifiants absents ou refusés : plus aucune connexion pour ce compte dans la tranche ; mot de passe refusé
            // marqué comme le font l'archivage et la synchro (effacé à sa mise à jour).
            if (a instanceof NoCredentials || a instanceof CredentialsRefused) {
              noSession.add(fid);
              if (a instanceof CredentialsRefused) {
                await db.doc(`accounts/${fid}`).set({ credentialsRefusedAt: FieldValue.serverTimestamp() }, { merge: true });
              }
            }
            throw a;
          });
        })
        .catch(async (e: any) => {
          if (!expired) throw e;
          await doc.ref.update({ status: "error", error: "Combat introuvable sur Leek Wars une heure après son lancement." });
          dropped++;
          return null;
        });
      if (!f) continue;
      if (f.status !== 2 && expired) {
        await doc.ref.update({ status: "error", error: "Combat toujours pas terminé une heure après son lancement." });
        dropped++;
        continue;
      }
      if (f.status !== 2) { // 2 : combat terminé
        running++;
        continue;
      }
      const summary = summarizeFight(f, ourFarmers);
      // Indicateurs (J8) calculés sur la même réponse : pas d'appel en plus. Leur échec ne bloque pas le résumé.
      let indicators = null;
      try {
        costOf ??= await loadCostOf();
        indicators = safeIndicators(f, summary.usNames, costOf);
      } catch (e: any) {
        console.error(`Combat ${doc.id} : catalogue des coûts illisible`, e?.message ?? e);
      }
      let aiVersion = null;
      if (!doc.get("aiVersion")) {
        try {
          pubs ??= await publicationsOf(uid);
          aiVersion = fightVersion(null, pubs, names.get(Number(doc.get("farmerId"))) ?? "", Number(f.date ?? 0));
        } catch (e: any) {
          console.error(`Combat ${doc.id} : publications illisibles`, e?.message ?? e);
        }
      }
      await doc.ref.set({
        ...summary, indicators, status: "done", doneAt: FieldValue.serverTimestamp(), ...(aiVersion ? { aiVersion } : {}),
      }, { merge: true });
      // Détail complet rangé pour l'export et les analyses ; le journal de l'IA l'est à la première analyse du combat.
      await saveFightRaw(f, "app").catch((e) => console.error(`Combat ${doc.id} : détail non rangé`, e?.message ?? e));
      done++;
    } catch (e: any) {
      console.error(`Combat ${doc.id} illisible`, e?.message);
    }
  }
  // Combats encore en attente : ceux de cette tranche non rangés ni abandonnés, plus ceux au-delà des 30 lus.
  const left = pending.size - done - dropped;
  const more = pendingMore(listed, pending.size, done + dropped);
  return { done, pending: left > 0 ? left : pending.size === PENDING_BATCH ? 1 : 0, listed, running, more };
}
