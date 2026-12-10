import { onCall, HttpsError } from "firebase-functions/v2/https";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { getFirestore, FieldValue, Timestamp, QueryDocumentSnapshot } from "firebase-admin/firestore";
import { requireMember } from "./access";
import { checkForced, dayAggregate, dayBounds, dayKey, daysToMark, docSize, FIGHT_FIELDS, SCHEMA } from "./statsDays";

/**
 * Stockage des totaux de l'écran Statistiques (`statsDays.ts`) :
 * - `statsJours/{uid}_{jour}` : agrégats d'un jour civil de Paris, recalculés en entier à partir de ses combats ;
 * - `statsDirty/{uid}_{jour}` : jour à recalculer, marqué par le déclencheur `markStatsDays` (collection fermée au client) ;
 * - `statsMeta/{uid}` : reprise de tous les combats (première fois, ou schéma changé), par pages, reprenable.
 * Le recalcul se fait dans `refreshStats`, appelé par l'app : jours marqués, jours demandés (`forcer`), puis reprise.
 */

/** Délai de `refreshStats` (s) et temps de travail d'un appel (ms) : le reste sert à ranger la reprise et répondre. */
const TIMEOUT_S = 300;
const BUDGET_MS = 90_000;
/** Combats lus par page pendant la reprise. */
const PAGE = 500;
/** Jours marqués lus par appel. */
const MAX_DIRTY = 200;
/** Garde-fou avant l'écriture d'un jour : la limite de Firestore est de 1 048 576 octets par document. */
const MAX_DOC_BYTES = 900_000;

/** Erreur dont le message peut être rendu à l'app. */
class DayError extends Error {}

const dayId = (uid: string, jour: string) => `${uid}_${jour}`;

/** Marque un jour à recalculer. Déjà marqué : rien à faire, sans lecture (pas de bouchon pendant les rafales d'écritures). */
async function markDay(uid: string, jour: string) {
  try {
    await getFirestore().doc(`statsDirty/${dayId(uid, jour)}`).create({ ownerUid: uid, jour, at: FieldValue.serverTimestamp() });
  } catch (e: any) {
    if (e?.code === 6) return; // ALREADY_EXISTS : le jour est déjà marqué.
    throw e;
  }
}

/**
 * Marque le jour d'un combat dont la vue utile aux statistiques change (`daysToMark`) : ancien et nouveau jour. Aucune
 * lecture, aucune écriture dans `fights` : le déclencheur ne se relance pas lui-même.
 */
export const markStatsDays = onDocumentWritten({ document: "fights/{id}", retry: false }, async (event) => {
  const days = daysToMark(event.data?.before.data() ?? null, event.data?.after.data() ?? null);
  for (const d of days) {
    await markDay(d.uid, d.jour).catch((e: any) =>
      console.error(`Combat ${event.params.id} : jour ${d.jour} non marqué pour les statistiques`, e?.message ?? e));
  }
});

/** Combats terminés d'un jour, champs utiles seulement, et l'heure de la lecture (`luA`). Index `fights (ownerUid, status, date DESC)`. */
async function readDay(uid: string, jour: string) {
  const { debut, fin } = dayBounds(jour);
  const snap = await getFirestore().collection("fights").where("ownerUid", "==", uid).where("status", "==", "done")
    .where("date", ">=", debut).where("date", "<", fin).orderBy("date", "desc").select(...FIGHT_FIELDS).get();
  return { rows: snap.docs.map((d) => d.data()), luA: snap.readTime };
}

/**
 * Écrit le document d'un jour à partir de ses combats lus à `luA`. Transaction : un document au même schéma écrit d'après
 * une lecture plus récente n'est pas écrasé. Jour sans combat compté et sans document : rien n'est écrit.
 */
async function writeDay(uid: string, jour: string, rows: any[], luA: Timestamp) {
  const db = getFirestore();
  const ref = db.doc(`statsJours/${dayId(uid, jour)}`);
  const { combats, groupes } = dayAggregate(rows);
  const doc = { ownerUid: uid, jour, schema: SCHEMA, ...dayBounds(jour), luA, combats, groupes };
  const size = docSize(ref.path, doc);
  if (size > MAX_DOC_BYTES) throw new DayError(`Jour ${jour} trop chargé : ${size} octets, ${MAX_DOC_BYTES} au plus.`);
  await db.runTransaction(async (t) => {
    const cur = await t.get(ref);
    const prev = cur.get("luA");
    if (cur.get("schema") === SCHEMA && prev instanceof Timestamp && prev.valueOf() > luA.valueOf()) return;
    if (!cur.exists && combats === 0) return;
    t.set(ref, doc);
  });
}

type Failure = { jour: string | null; erreur: string };
const failure = (jour: string | null, e: any): Failure => ({
  jour, erreur: e instanceof DayError ? e.message : "Recalcul impossible : détail dans le journal du serveur.",
});

type Resume = { etat: "faite" | "en-cours" | "occupee"; jours: number };

/**
 * Reprise de tous les combats terminés de `uid`, du plus récent au plus ancien, par pages de PAGE, jusqu'à `deadline` :
 * un jour est écrit dès que la lecture passe au jour d'avant. Curseur dans `statsMeta/{uid}.reprise` : borne exclusive
 * sur `date` (début du dernier jour écrit), le jour entamé est relu à l'appel suivant. Un seul appel à la fois (`jusqua`).
 * Finie : `statsMeta.schema` = SCHEMA. Un jour en échec est marqué (`statsDirty`) et la reprise continue.
 */
async function resume(uid: string, deadline: number, failures: Failure[]): Promise<Resume> {
  const db = getFirestore();
  const meta = db.doc(`statsMeta/${uid}`);
  const start = await db.runTransaction(async (t) => {
    const m = (await t.get(meta)).data() ?? {};
    const r = m.reprise ?? {};
    const jours = r.schema === SCHEMA && Number.isInteger(r.jours) ? r.jours : 0;
    if (m.schema === SCHEMA && r.etat === "faite") return { etat: "faite" as const, jours };
    if (r.schema === SCHEMA && Number(r.jusqua) > Date.now()) return { etat: "occupee" as const, jours };
    const curseur: number | null = r.schema === SCHEMA && typeof r.curseur === "number" ? r.curseur : null;
    t.set(meta, {
      ownerUid: uid, reprise: { etat: "en-cours", schema: SCHEMA, curseur, jours, jusqua: deadline + 60_000 },
      majA: FieldValue.serverTimestamp(),
    }, { merge: true });
    return { etat: "a-faire" as const, jours, curseur };
  });
  if (start.etat !== "a-faire") return start;

  let { curseur, jours } = start;
  let fini = false;
  const write = async (d: { jour: string; rows: any[]; luA: Timestamp }) => {
    try {
      await writeDay(uid, d.jour, d.rows, d.luA);
    } catch (e: any) {
      console.error(`Statistiques : reprise, jour ${d.jour} non écrit`, e?.message ?? e);
      failures.push(failure(d.jour, e));
      await markDay(uid, d.jour).catch((w: any) => console.error(`Statistiques : jour ${d.jour} non marqué`, w?.message ?? w));
    }
    jours++;
    curseur = dayBounds(d.jour).debut;
  };
  try {
    let q = db.collection("fights").where("ownerUid", "==", uid).where("status", "==", "done");
    if (curseur != null) q = q.where("date", "<", curseur);
    q = q.orderBy("date", "desc").select(...FIGHT_FIELDS).limit(PAGE);
    let after: QueryDocumentSnapshot | null = null;
    // Jour en cours de lecture ; `luA` : lecture de sa première page (la plus ancienne des deux s'il est à cheval).
    let day: { jour: string; rows: any[]; luA: Timestamp } | null = null;
    pages: while (Date.now() < deadline) {
      const page: FirebaseFirestore.QuerySnapshot = await (after ? q.startAfter(after) : q).get();
      for (const d of page.docs) {
        const date = d.get("date");
        if (typeof date !== "number" || !Number.isFinite(date)) continue;
        const jour = dayKey(date);
        if (day && day.jour !== jour) {
          await write(day);
          day = null;
          if (Date.now() >= deadline) break pages;
        }
        day ??= { jour, rows: [], luA: page.readTime };
        day.rows.push(d.data());
      }
      if (page.size < PAGE) {
        if (day) await write(day);
        fini = true;
        break;
      }
      after = page.docs[page.size - 1];
    }
  } catch (e: any) {
    console.error(`Statistiques : reprise de ${uid} interrompue`, e?.message ?? e);
    failures.push(failure(null, e));
  }
  await meta.set({
    ...(fini ? { schema: SCHEMA } : {}),
    reprise: { etat: fini ? "faite" : "en-cours", schema: SCHEMA, curseur, jours, jusqua: 0 },
    majA: FieldValue.serverTimestamp(),
  }, { merge: true });
  return { etat: fini ? "faite" : "en-cours", jours };
}

/**
 * Met à jour les totaux par jour de l'appelant, dans la limite de BUDGET_MS :
 * 1. jours marqués par le déclencheur, les plus récents d'abord : marqueur supprimé avant la lecture (précondition sur sa
 *    date : s'il a changé ou disparu, un autre recalcul a pris ce jour), puis lecture des combats et écriture du jour ;
 * 2. jours de `forcer` (`AAAA-MM-JJ`, 40 au plus) : relevé ou lot d'analyse fini, au cas où un déclencheur serait en
 *    retard ; hors délai, marqués pour l'appel suivant ;
 * 3. reprise de tous les combats si elle n'est pas finie au schéma courant (`resume`).
 * Rend `{schema, refaits, reste, reprise: {etat, jours}, erreurs: [{jour, erreur}], encore}` : jours recalculés par les
 * étapes 1 et 2, jours encore marqués, état de la reprise (`faite`, `en-cours`, `occupee` par un autre appel) et jours
 * parcourus par elle depuis son début, échecs (jour remarqué, repris plus tard), `encore` : rappeler pour finir.
 */
export const refreshStats = onCall({ timeoutSeconds: TIMEOUT_S, memory: "512MiB" }, async (req) => {
  const uid = await requireMember(req);
  const forced = checkForced(req.data?.forcer);
  if (!forced.ok) throw new HttpsError("invalid-argument", forced.error);
  const db = getFirestore();
  const deadline = Date.now() + BUDGET_MS;
  const refaits: string[] = [];
  const erreurs: Failure[] = [];
  const redo = async (jour: string) => {
    try {
      const { rows, luA } = await readDay(uid, jour);
      await writeDay(uid, jour, rows, luA);
      refaits.push(jour);
    } catch (e: any) {
      console.error(`Statistiques : jour ${jour} non recalculé`, e?.message ?? e);
      erreurs.push(failure(jour, e));
      await markDay(uid, jour).catch((w: any) => console.error(`Statistiques : jour ${jour} non marqué`, w?.message ?? w));
    }
  };

  const dirty = (await db.collection("statsDirty").where("ownerUid", "==", uid).limit(MAX_DIRTY).get()).docs
    .sort((a, b) => String(b.get("jour")).localeCompare(String(a.get("jour"))));
  for (const d of dirty) {
    if (Date.now() >= deadline) break;
    const jour = String(d.get("jour"));
    try {
      await d.ref.delete({ lastUpdateTime: d.updateTime });
    } catch (e: any) {
      // FAILED_PRECONDITION ou NOT_FOUND : marqueur repris par un autre appel, ou reposé depuis (traité au prochain appel).
      if (e?.code === 9 || e?.code === 5) continue;
      console.error(`Statistiques : marqueur du jour ${jour} non supprimé`, e?.message ?? e);
      erreurs.push(failure(jour, e));
      continue;
    }
    await redo(jour);
  }

  for (const jour of forced.jours) {
    if (refaits.includes(jour)) continue;
    if (Date.now() < deadline) {
      await redo(jour);
      continue;
    }
    await markDay(uid, jour).catch((e: any) => {
      console.error(`Statistiques : jour ${jour} non marqué`, e?.message ?? e);
      erreurs.push(failure(jour, e));
    });
  }

  const reprise = Date.now() < deadline ? await resume(uid, deadline, erreurs) : await resumeState(uid);
  const reste = (await db.collection("statsDirty").where("ownerUid", "==", uid).count().get()).data().count;
  return { schema: SCHEMA, refaits, reste, reprise, erreurs, encore: reste > 0 || reprise.etat !== "faite" };
});

/** État de la reprise sans la faire avancer (délai de l'appel épuisé). */
async function resumeState(uid: string): Promise<Resume> {
  const m = (await getFirestore().doc(`statsMeta/${uid}`).get()).data() ?? {};
  const r = m.reprise ?? {};
  const jours = r.schema === SCHEMA && Number.isInteger(r.jours) ? r.jours : 0;
  return { etat: m.schema === SCHEMA && r.etat === "faite" ? "faite" : "en-cours", jours };
}
