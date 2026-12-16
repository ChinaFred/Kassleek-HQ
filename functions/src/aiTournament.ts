import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { lwAuth, LwError, NoCredentials, CredentialsRefused } from "./session";
import { ACCOUNTS_KEY } from "./crypto";
import { requireMember } from "./access";
import { credentialsMarked } from "./fights";
import { saveFightRaw, saveLogsRaw } from "./rawStore";

/**
 * Combats du tournoi d'IA de Leek Wars (onglet « Tournois » de l'écran Combats), gardés dans Firestore pour être relus sans
 * repasser par Leek Wars :
 * - `aiTournamentFights/{combat}-{fermier}` : une ligne par combat et par compte (manche, mode, nuit, résultat, adversaire),
 *   lue dans `ai-tournament/my-fights/<manche>/<nuit>` avec la session du compte : une requête par nuit, sans `fight/get` ;
 * - `fightRaw/{combat}` (+ `logs/{fermier}`) : le détail et le journal de l'IA, marqués `tournoi: true`, lus un par un par
 *   `fight/get` et `fight/get-logs`. `fight/get` a un quota chez Leek Wars (`fight_read_quota`, environ 1 000 lectures, partagé
 *   avec la synchro) : un combat rangé n'est jamais relu, chaque appel range `MAX_DETAILS` détails au plus (défaites d'abord,
 *   puis nuls, puis victoires) et s'arrête au premier refus de quota ; la suite se reprend plus tard ;
 * - `aiTournamentMeta/{uid}` : semaine et manches lues, nuits dont la liste est définitive (jamais redemandées), dernier relevé.
 * Fonctions pures testées par `test/aiTournament.test.js`.
 */

/** Détails (`fight/get` + journal) rangés par appel, au plus. */
export const MAX_DETAILS = 40;
/** Durée d'un appel avant de rendre la main (l'app rappelle tant que `more`). */
const BUDGET_MS = 30_000;
const NIGHTS = [1, 2, 3, 4];
const MODES: Record<number, string> = { 1: "Solo", 2: "Éleveur", 3: "Battle royale", 4: "Équipe", 5: "Guerre" };
const FINISHED = 2;
/** Refus du détail avant d'abandonner un combat. */
const MAX_FAILURES = 3;
/** Pause après un refus de quota de Leek Wars (attente relevée : environ 47 min). */
const QUOTA_PAUSE_MS = 50 * 60_000;
/** Ids essayés en descendant pour trouver la semaine jouée d'avant. */
const PREVIOUS_TRIES = 12;

export const modeName = (mode: unknown): string => MODES[Number(mode)] ?? `Mode ${mode}`;

/** Combats d'une réponse de `ai-tournament/my-fights` (`{fights: [...]}` ou liste nue), sans doublon ni entrée sans id. */
export function entriesOf(payload: any): any[] {
  const list = Array.isArray(payload) ? payload : Array.isArray(payload?.fights) ? payload.fights : [];
  const seen = new Set<number>();
  return list.filter((e: any) => {
    const id = Number(e?.id);
    if (!e || typeof e !== "object" || !Number.isInteger(id) || id <= 0 || seen.has(id)) return false;
    seen.add(id);
    return true;
  });
}

/** Résultat vu par le compte : Leek Wars rend `win`, `draw` ou `defeat` ; sinon déduit du vainqueur et du camp, sinon null. */
export function resultOf(e: any, farmerId: number): "win" | "draw" | "loss" | null {
  if (e?.result === "win" || e?.result === "draw") return e.result;
  if (e?.result === "defeat" || e?.result === "loss") return "loss";
  const side = Number(e?.farmer1) === farmerId ? 1 : Number(e?.farmer2) === farmerId ? 2 : null;
  if (e?.winner === 0) return "draw";
  if (side == null || (e?.winner !== 1 && e?.winner !== 2)) return null;
  return e.winner === side ? "win" : "loss";
}

/** Nom de l'adversaire quand la ligne oppose deux fermiers (solo, éleveur) ; null dans les modes à plusieurs. */
export function opponentOf(e: any, farmerId: number): string | null {
  const name = Number(e?.farmer1) === farmerId ? e?.farmer2_name : Number(e?.farmer2) === farmerId ? e?.farmer1_name : null;
  return typeof name === "string" && name ? name.slice(0, 60) : null;
}

type Round = { weekId?: number | null; id: number; round: number | null; mode: number | null; week: string | null; ranked: number; nights: Record<string, number> };

/** Manches d'une réponse de `ai-tournament/get-week` : id, mode, nuits jouées (`ranked`) et heure de chaque nuit. */
export function roundsOf(payload: any): Round[] {
  const list = Array.isArray(payload?.tournaments) ? payload.tournaments : [];
  return list.filter((t: any) => Number.isInteger(t?.id) && t.id > 0).map((t: any) => ({
    id: t.id, round: Number.isInteger(t.round) ? t.round : null, mode: Number.isInteger(t.mode) ? t.mode : null,
    week: typeof t.week === "string" ? t.week.slice(0, 10) : null,
    ranked: Number.isInteger(t.ranked) ? t.ranked : 0,
    nights: Object.fromEntries(NIGHTS.map((n) => [String(n), Number(t.night_times?.[n] ?? 0)])),
  }));
}

/** Refus de quota ou de débit de Leek Wars : on s'arrête, la suite se reprend plus tard. */
export const quotaRefusal = (e: any): boolean => e instanceof LwError && (e.status === 429 || /quota|rate_limit/i.test(e.code));

const listKey = (farmerId: number, roundId: number, night: number) => `${farmerId}-${roundId}-${night}`;

/**
 * Relève les combats du tournoi d'IA des comptes de l'appelant. `week` : id de la semaine (0 ou absent : la dernière) ;
 * `details` : détails à ranger pendant cet appel (0 à `MAX_DETAILS`, défaut `MAX_DETAILS`) ; `roundId` : détails de cette
 * manche seulement. Rend ce qui a été fait, `restants` (combats sans détail) et `more` (rappeler pour continuer).
 */
export const syncAiTournament = onCall({ secrets: [ACCOUNTS_KEY], timeoutSeconds: 120, memory: "512MiB", maxInstances: 2 }, async (req) =>
  releveTournoi(await requireMember(req), req.data));

/** Relevé des combats du tournoi d'un membre (appel de l'app ou relevé horaire, `{details: 0}` : listes seules). */
export async function releveTournoi(uid: string, data: any, budgetMs = BUDGET_MS) {
  const deadline = Date.now() + budgetMs;
  const week = Number.isInteger(data?.week) && data.week > 0 && data.week < 1e6 ? Number(data.week) : 0;
  const wanted = Math.min(MAX_DETAILS, Math.max(0, Number.isInteger(data?.details) ? Number(data.details) : MAX_DETAILS));
  const roundId = Number.isInteger(data?.roundId) && data.roundId > 0 && data.roundId < 1e9 ? Number(data.roundId) : null;
  const db = getFirestore();
  const accounts = (await db.collection("accounts").where("ownerUid", "==", uid).get()).docs
    .filter((d) => !credentialsMarked(d.data()))
    .map((d) => ({ farmerId: Number(d.get("farmerId")), name: String(d.get("name") ?? d.id) }))
    .filter((a) => Number.isInteger(a.farmerId));
  if (!accounts.length) throw new HttpsError("failed-precondition", "Aucun compte avec un mot de passe valide : ajoute ou mets à jour un compte.");

  const metaRef = db.doc(`aiTournamentMeta/${uid}`);
  const meta = (await metaRef.get()).data() ?? {};
  const lists: Record<string, any> = meta.lists ?? {};
  // Refus de quota récent : aucun appel à Leek Wars avant `QUOTA_PAUSE_MS` (un rappel en boucle ne coûte rien à la synchro).
  const quotaAt = meta.quotaAt?.toMillis?.() ?? 0;
  if (Date.now() - quotaAt < QUOTA_PAUSE_MS) {
    return { listes: 0, nouveaux: 0, details: 0, restants: null, quota: true, erreurs: [], more: false, reprise: quotaAt + QUOTA_PAUSE_MS };
  }
  const erreurs: string[] = [];
  let listes = 0, nouveaux = 0, quota = false, more = false;

  // 1. Listes : une requête par compte, manche et nuit jouée ; une nuit classée (définitive) n'est jamais redemandée.
  // Semaine demandée ou la dernière ; si elle n'a encore aucune nuit jouée (semaine suivante déjà ouverte), la semaine
  // jouée d'avant est relevée aussi : ses ids ne se suivent pas (8 puis 14), on descend jusqu'à la trouver (retenue dans le méta).
  let rounds: Round[] = [];
  let tournament: any = null;
  const nowS = Date.now() / 1000;
  const played = (list: Round[]) => list.some((r) => r.ranked > 0 || NIGHTS.some((n) => r.nights[String(n)] > 0 && r.nights[String(n)] <= nowS));
  const weekOf = async (id: number) => {
    const got = await lwAuth<any>(accounts[0].farmerId, "GET", `ai-tournament/get-week/${id}/0`);
    const t = got?.tournament ?? null;
    return { t, rounds: roundsOf(got).map((r) => ({ ...r, weekId: Number.isInteger(t?.id) ? Number(t.id) : null })) };
  };
  let previousOf: Record<string, number> | null = null;
  try {
    const first = await weekOf(week);
    tournament = first.t;
    rounds = first.rounds;
    const firstId = Number(first.t?.id);
    if (!played(rounds) && Number.isInteger(firstId)) {
      const known = Number(meta.previousOf?.[String(firstId)]);
      for (let id = Number.isInteger(known) && known > 0 ? known : firstId - 1, tries = 0; id > 0 && tries < PREVIOUS_TRIES; id--, tries++) {
        const prev = await weekOf(id).catch((e: any) => {
          if (e instanceof LwError && !quotaRefusal(e) && e.status !== 401) return null; // semaine inexistante
          throw e;
        });
        if (!prev || !prev.rounds.length) continue;
        previousOf = { [String(firstId)]: id };
        if (played(prev.rounds)) {
          tournament = prev.t;
          rounds = prev.rounds;
        }
        break;
      }
    }
  } catch (e: any) {
    if (e instanceof NoCredentials || e instanceof CredentialsRefused) throw new HttpsError("failed-precondition", e.message);
    console.error("Tournoi d'IA : semaine illisible", e?.message ?? e);
    throw new HttpsError("unavailable", `Leek Wars ne rend pas le tournoi d'IA (${e?.code ?? e?.message ?? e}).`);
  }
  const newLists: Record<string, any> = {};
  accounts: for (const acc of accounts) {
    for (const r of rounds) {
      for (const night of NIGHTS) {
        const key = listKey(acc.farmerId, r.id, night);
        const started = r.nights[String(night)] > 0 && r.nights[String(night)] <= nowS;
        if (lists[key]?.final || (!started && night > r.ranked)) continue;
        if (Date.now() > deadline) {
          more = true;
          break accounts;
        }
        let entries: any[];
        try {
          entries = entriesOf(await lwAuth(acc.farmerId, "GET", `ai-tournament/my-fights/${r.id}/${night}`));
        } catch (e: any) {
          if (quotaRefusal(e)) {
            quota = true;
            break accounts;
          }
          const msg = `${acc.name} : liste refusée par Leek Wars (${e instanceof LwError ? e.code : e?.message ?? e})`;
          console.error(`Tournoi d'IA : my-fights ${r.id}/${night}`, msg);
          if (!erreurs.includes(msg)) erreurs.push(msg);
          // Compte sans session ou non inscrit : inutile d'insister sur ses autres nuits.
          continue accounts;
        }
        listes++;
        for (let i = 0; i < entries.length; i += 200) {
          const chunk = entries.slice(i, i + 200);
          const refs = chunk.map((e) => db.doc(`aiTournamentFights/${e.id}-${acc.farmerId}`));
          const existing = await db.getAll(...refs, { fieldMask: ["id"] });
          const batch = db.batch();
          let writes = 0;
          for (const [k, e] of chunk.entries()) {
            if (existing[k].exists) continue;
            batch.set(refs[k], {
              id: Number(e.id), ownerUid: uid, farmerId: acc.farmerId, farmerName: acc.name,
              weekId: r.weekId ?? null, week: r.week,
              roundId: r.id, round: r.round, mode: r.mode, night,
              date: Number(e.date ?? 0) || null, duration: Number.isFinite(e.duration) ? e.duration : null,
              result: resultOf(e, acc.farmerId), opponent: opponentOf(e, acc.farmerId),
              warnings: Number.isFinite(e.warnings) ? e.warnings : null, errors: Number.isFinite(e.errors) ? e.errors : null,
              // Ligne telle que Leek Wars la rend (bornée) : champs des modes à plusieurs gardés pour plus tard.
              entry: JSON.stringify(e).slice(0, 3000),
              detail: "non", failures: 0, listedAt: FieldValue.serverTimestamp(),
            });
            writes++;
          }
          if (writes) await batch.commit();
          nouveaux += writes;
        }
        newLists[key] = { n: entries.length, final: night <= r.ranked, at: Date.now() };
      }
    }
  }
  await metaRef.set({
    ownerUid: uid, updatedAt: FieldValue.serverTimestamp(),
    ...(rounds.length ? { weekId: tournament?.id ?? null, week: tournament?.week ?? rounds[0].week, rounds: rounds.map((r) => ({ ...r, modeName: modeName(r.mode) })) } : {}),
    ...(Object.keys(newLists).length ? { lists: newLists } : {}),
    ...(previousOf ? { previousOf } : {}),
  }, { merge: true });

  // 2. Détails : défaites, puis nuls, puis victoires ; jamais un combat déjà rangé ; arrêt au premier refus de quota.
  let details = 0;
  const base = () => {
    let q = db.collection("aiTournamentFights").where("ownerUid", "==", uid).where("detail", "==", "non");
    if (roundId != null) q = q.where("roundId", "==", roundId);
    return q;
  };
  const names = new Set(accounts.map((a) => a.farmerId));
  results: for (const result of ["loss", "draw", "win", null]) {
    if (quota || details >= wanted) break;
    const docs = (await base().where("result", "==", result).limit(wanted - details).get()).docs;
    for (const doc of docs) {
      if (details >= wanted) break results;
      if (Date.now() > deadline) {
        more = true;
        break results;
      }
      const id = Number(doc.get("id")), farmerId = Number(doc.get("farmerId"));
      if (!names.has(farmerId)) continue;
      try {
        const rawRef = db.doc(`fightRaw/${id}`);
        const raw = await rawRef.get();
        let hasFight = raw.exists && raw.get("fight") != null;
        if (!hasFight) {
          const f = await lwAuth<any>(farmerId, "GET", `fight/get/${id}`, undefined, { relogin: false });
          if (f?.status !== FINISHED) throw new Error("combat pas terminé");
          hasFight = await saveFightRaw(f, "tournoi-ia");
          if (!hasFight) {
            await doc.ref.update({ detail: "echec", detailError: "détail trop gros" });
            continue;
          }
        }
        if (!raw.get("tournoi")) await rawRef.set({ tournoi: true }, { merge: true });
        let logs = Array.isArray(raw.get("logsFarmers")) && raw.get("logsFarmers").includes(farmerId);
        if (!logs) {
          try {
            logs = await saveLogsRaw(id, farmerId, await lwAuth(farmerId, "GET", `fight/get-logs/${id}`, undefined, { relogin: false }), "tournoi-ia");
          } catch (e: any) {
            if (quotaRefusal(e) || e instanceof NoCredentials || e instanceof CredentialsRefused) throw e;
            console.warn(`Tournoi d'IA : journal du combat ${id} (${farmerId}) refusé`, e?.message ?? e);
          }
        }
        await doc.ref.update({ detail: logs ? "ok" : "sans-journal", detailAt: FieldValue.serverTimestamp() });
        details++;
      } catch (e: any) {
        if (quotaRefusal(e)) {
          quota = true;
          break results;
        }
        if (e instanceof NoCredentials || e instanceof CredentialsRefused) {
          names.delete(farmerId);
          erreurs.push(e.message);
          continue;
        }
        const failures = Number(doc.get("failures") ?? 0) + 1;
        console.error(`Tournoi d'IA : détail du combat ${id} refusé`, e?.message ?? e);
        await doc.ref.update({ failures, ...(failures >= MAX_FAILURES ? { detail: "echec", detailError: String(e?.code ?? e?.message ?? e).slice(0, 200) } : {}) });
      }
    }
  }
  const restants = (await base().count().get()).data().count;
  if (quota) await metaRef.set({ quotaAt: FieldValue.serverTimestamp() }, { merge: true });
  return { listes, nouveaux, details, restants, quota, erreurs: erreurs.slice(0, 5), more: more && !quota };
}
