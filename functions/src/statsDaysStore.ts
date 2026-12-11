import { onCall, HttpsError } from "firebase-functions/v2/https";
import { onDocumentWritten } from "firebase-functions/v2/firestore";
import { getFirestore, FieldValue, Timestamp, QueryDocumentSnapshot } from "firebase-admin/firestore";
import { requireMember } from "./access";
import {
  checkForced, dayAggregate, dayBounds, dayKey, daysToMark, docSize, encoreOf, FIGHT_FIELDS, FORCED_WINDOW_DAYS, MAX_FAILURES,
  retryState, SCHEMA,
} from "./statsDays";

/**
 * Stockage des totaux de l'écran Statistiques (`statsDays.ts`) :
 * - `statsJours/{uid}_{jour}` : agrégats d'un jour civil de Paris, recalculés en entier à partir de ses combats ;
 * - `statsDirty/{uid}_{jour}` : jour à recalculer, marqué par le déclencheur `markStatsDays` (collection fermée au client),
 *   avec ses échecs de suite (`echecs`) et l'heure du dernier essai (`dernierEssai`, ms) ;
 * - `statsMeta/{uid}` : reprise de tous les combats (première fois, ou schéma changé), par pages, reprenable ; réservation
 *   d'un appel (`appelJusqua`, ms).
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
/** Jours forcés (`forcer`) recalculés par éleveur et par jour UTC : un relevé en force deux, un lot d'analyse quelques-uns. */
const DAILY_FORCED = 300;
/**
 * Événement du déclencheur plus vieux que ce délai : abandonné. Choix assumé : un événement encore rejoué après une heure
 * échoue de façon déterministe, et `retry` le rejouerait jusqu'à 7 jours (coût, journal saturé). Le jour n'est alors pas
 * marqué et ses totaux peuvent rester incomplets sans `totauxPartiels` ; l'abandon est journalisé, et le jour se rattrape
 * par le prochain combat écrit ce jour-là, par un recalcul forcé (`forcer` : fin de relevé ou de lot d'analyse) ou par une
 * reprise (changement de schéma).
 */
const MAX_EVENT_AGE_MS = 60 * 60_000;

/** Erreur dont le message peut être rendu à l'app. */
class DayError extends Error {}
/** Reprise arrêtée sur un jour ni écrit ni marqué (`resume`). */
class ResumeStopped extends Error {}

const dayId = (uid: string, jour: string) => `${uid}_${jour}`;
const markerRef = (uid: string, jour: string) => getFirestore().doc(`statsDirty/${dayId(uid, jour)}`);

/**
 * Marque un jour à recalculer : marqueur reposé sans échec (`echecs`), sa nouvelle date fait échouer la suppression d'un
 * recalcul en cours (précondition), qui le laisse pour l'appel suivant.
 */
async function markDay(uid: string, jour: string) {
  await markerRef(uid, jour).set({ ownerUid: uid, jour, at: FieldValue.serverTimestamp() });
}

/**
 * Note l'échec du recalcul d'un jour sur son marqueur lu avant le recalcul (`snap`, null : non lu) : échecs + 1 et heure
 * de l'essai (`retryState`). Marqueur reposé ou créé depuis (nouvelle écriture de combat) : laissé tel quel, sans échec.
 */
async function noteFailure(uid: string, jour: string, snap: FirebaseFirestore.DocumentSnapshot | null) {
  const n = snap?.exists ? Math.trunc(Number(snap.get("echecs")) || 0) + 1 : 1;
  const data = { echecs: n, dernierEssai: Date.now() };
  try {
    if (snap?.exists) await snap.ref.update(data, { lastUpdateTime: snap.updateTime! });
    else await markerRef(uid, jour).create({ ownerUid: uid, jour, at: FieldValue.serverTimestamp(), ...data });
  } catch (e: any) {
    // FAILED_PRECONDITION, NOT_FOUND, ALREADY_EXISTS : marqueur reposé, repris ou créé depuis : il porte l'état à jour.
    if (e?.code === 9 || e?.code === 5 || e?.code === 6) return;
    throw e;
  }
}

/**
 * Marque le jour d'un combat dont la vue utile aux statistiques change (`daysToMark`) : ancien et nouveau jour. Aucune
 * lecture, aucune écriture dans `fights` : le déclencheur ne se relance pas lui-même. Un échec est relancé : Firestore
 * rejoue l'événement (`retry`), abandonné après MAX_EVENT_AGE_MS.
 */
export const markStatsDays = onDocumentWritten({ document: "fights/{id}", retry: true }, async (event) => {
  const age = Date.now() - Date.parse(event.time);
  if (age > MAX_EVENT_AGE_MS) {
    console.error(`Combat ${event.params.id} : événement de ${Math.round(age / 60_000)} min abandonné, jours non marqués pour les statistiques`);
    return;
  }
  const days = daysToMark(event.data?.before.data() ?? null, event.data?.after.data() ?? null);
  for (const d of days) await markDay(d.uid, d.jour);
});

/** Message rendu quand l'index des marqueurs est encore en construction (quelques minutes après son déploiement). */
export const DIRTY_INDEX_BUILDING =
  "Index des jours à recalculer en construction après une mise à jour du serveur : réessaie dans quelques minutes.";

/**
 * Requête des marqueurs `statsDirty` de `uid`, du jour le plus récent au plus ancien, à partir de `debut` (null : tous),
 * `limit` au plus. Index `statsDirty (ownerUid, jour DESC)`. Sans tri, Firestore rendrait les identifiants `{uid}_{jour}`
 * croissants : les jours les plus anciens, et la limite couperait les récents.
 */
export function dirtyQuery(
  col: FirebaseFirestore.Query, uid: string, debut: string | null, limit: number,
): FirebaseFirestore.Query {
  let q = col.where("ownerUid", "==", uid);
  if (debut != null) q = q.where("jour", ">=", debut);
  return q.orderBy("jour", "desc").limit(limit);
}

/**
 * Marqueurs de `uid` (voir `dirtyQuery`), `limit` au plus ; `plus` : il en reste au-delà (un de plus est lu). Index en
 * construction (FAILED_PRECONDITION) : erreur `unavailable` avec un message clair, jamais une liste vide silencieuse.
 */
export async function readDirty(uid: string, debut: string | null, limit: number) {
  let snap: FirebaseFirestore.QuerySnapshot;
  try {
    snap = await dirtyQuery(getFirestore().collection("statsDirty"), uid, debut, limit + 1).get();
  } catch (e: any) {
    if (e?.code === 9) {
      console.error(`Statistiques : marqueurs de ${uid} illisibles (index manquant ou en construction)`, e?.message ?? e);
      throw new HttpsError("unavailable", DIRTY_INDEX_BUILDING);
    }
    throw e;
  }
  return { docs: snap.docs.slice(0, limit), plus: snap.size > limit };
}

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

/** Jours parcourus par la reprise au schéma courant (`statsMeta/{uid}`). */
const resumedDays = (m: any): number => {
  const r = m?.reprise ?? {};
  return r.schema === SCHEMA && Number.isInteger(r.jours) ? r.jours : 0;
};

/**
 * Reprise de tous les combats terminés de `uid`, du plus récent au plus ancien, par pages de PAGE, jusqu'à `deadline` :
 * un jour est écrit dès que la lecture passe au jour d'avant. Curseur dans `statsMeta/{uid}.reprise` : borne exclusive
 * sur `date` (début du dernier jour écrit), le jour entamé est relu à l'appel suivant. Un seul appel à la fois : la
 * réservation de `refreshStats` (`appelJusqua`) court jusqu'au délai de la fonction, qui ne peut pas le dépasser.
 * Finie : `statsMeta.schema` = SCHEMA. Un jour en échec est marqué en échec (`noteFailure`) et la reprise continue ; si
 * le marqueur ne peut pas être posé non plus, la reprise s'arrête avant ce jour (curseur inchangé) : il est relu à
 * l'appel suivant au lieu d'être perdu sous une reprise « faite ». `enErreur` : arrêtée par une erreur.
 */
async function resume(uid: string, deadline: number, failures: Failure[], failed: Set<string>): Promise<Resume & { enErreur: boolean }> {
  const db = getFirestore();
  const meta = db.doc(`statsMeta/${uid}`);
  const m = (await meta.get()).data() ?? {};
  const r = m.reprise ?? {};
  let jours = resumedDays(m);
  if (m.schema === SCHEMA && r.etat === "faite") return { etat: "faite", jours, enErreur: false };
  let curseur: number | null = r.schema === SCHEMA && typeof r.curseur === "number" ? r.curseur : null;
  let fini = false;
  let enErreur = false;
  const write = async (d: { jour: string; rows: any[]; luA: Timestamp }) => {
    try {
      await writeDay(uid, d.jour, d.rows, d.luA);
    } catch (e: any) {
      console.error(`Statistiques : reprise, jour ${d.jour} non écrit`, e?.message ?? e);
      failures.push(failure(d.jour, e));
      failed.add(d.jour);
      try {
        await noteFailure(uid, d.jour, null);
      } catch (w: any) {
        console.error(`Statistiques : reprise arrêtée, jour ${d.jour} ni écrit ni marqué`, w?.message ?? w);
        throw new ResumeStopped();
      }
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
    // ResumeStopped : déjà journalisé et rendu avec son jour.
    if (!(e instanceof ResumeStopped)) {
      console.error(`Statistiques : reprise de ${uid} interrompue`, e?.message ?? e);
      failures.push(failure(null, e));
    }
    enErreur = true;
  }
  await meta.set({
    ...(fini ? { schema: SCHEMA } : {}),
    reprise: { etat: fini ? "faite" : "en-cours", schema: SCHEMA, curseur, jours },
    majA: FieldValue.serverTimestamp(),
  }, { merge: true });
  return { etat: fini ? "faite" : "en-cours", jours, enErreur };
}

/**
 * Prend jusqu'à `want` jours forcés dans le plafond journalier DAILY_FORCED de `uid` (même document que `quota`,
 * `github.ts`) et rend le nombre accordé.
 */
async function forcedQuota(uid: string, want: number): Promise<number> {
  const db = getFirestore();
  const ref = db.doc(`usage/statsforcer-${uid}-${new Date().toISOString().slice(0, 10)}`);
  return db.runTransaction(async (t) => {
    const n = ((await t.get(ref)).get("calls") as number | undefined) ?? 0;
    const ok = Math.max(0, Math.min(want, DAILY_FORCED - n));
    if (ok > 0) t.set(ref, { calls: n + ok, uid }, { merge: true });
    return ok;
  });
}

/**
 * Met à jour les totaux par jour de l'appelant, dans la limite de BUDGET_MS. Un seul appel à la fois par éleveur
 * (réservation `statsMeta/{uid}.appelJusqua`) : sinon rend aussitôt `reprise.etat` = `occupee` et `encore`.
 * 1. jours marqués par le déclencheur, les plus récents d'abord, sauf ceux en attente après un échec ou abandonnés
 *    (`retryState`) : lecture des combats, écriture du jour, puis suppression du marqueur avec précondition sur sa date
 *    (reposé entre-temps par une écriture de combat : gardé pour l'appel suivant). Une instance qui meurt avant la
 *    suppression laisse le marqueur : le jour n'est jamais perdu. Coût assumé : le déclencheur fait un `set` (une
 *    écriture) à chaque changement de la vue utile d'un combat, au lieu d'un `create` refusé quand le jour était marqué ;
 * 2. jours de `forcer` (`AAAA-MM-JJ`, 40 au plus, FORCED_WINDOW_DAYS derniers jours) : relevé ou lot d'analyse fini, au cas
 *    où un déclencheur serait en retard ; recalculés même en attente ou abandonnés ; DAILY_FORCED par jour, au-delà
 *    ignorés ; hors délai, marqués pour l'appel suivant ;
 * 3. reprise de tous les combats si elle n'est pas finie au schéma courant (`resume`).
 * Rend `{schema, refaits, reste, differes, reprise: {etat, jours}, erreurs: [{jour, erreur}], encore}` : jours recalculés
 * par les étapes 1 et 2, jours encore marqués, dont `differes` en attente après un échec, abandonnés ou en échec pendant
 * l'appel, état de la reprise (`faite`, `en-cours`, `occupee` : un autre appel du même éleveur travaille) et jours
 * parcourus par elle depuis son début, échecs et jours abandonnés ou ignorés, `encore` : rappeler fera avancer (`encoreOf`).
 */
export const refreshStats = onCall({ timeoutSeconds: TIMEOUT_S, memory: "512MiB" }, async (req) => {
  const uid = await requireMember(req);
  const forced = checkForced(req.data?.forcer);
  if (!forced.ok) throw new HttpsError("invalid-argument", forced.error);
  const db = getFirestore();
  const meta = db.doc(`statsMeta/${uid}`);
  const countDirty = async () => (await db.collection("statsDirty").where("ownerUid", "==", uid).count().get()).data().count;

  const lock = await db.runTransaction(async (t) => {
    const m = (await t.get(meta)).data() ?? {};
    if (Number(m.appelJusqua) > Date.now()) return { libre: false, jours: resumedDays(m) };
    t.set(meta, { ownerUid: uid, appelJusqua: Date.now() + TIMEOUT_S * 1000 + 10_000 }, { merge: true });
    return { libre: true, jours: 0 };
  });
  if (!lock.libre) {
    return {
      schema: SCHEMA, refaits: [], reste: await countDirty(), differes: 0, reprise: { etat: "occupee", jours: lock.jours },
      erreurs: [], encore: true,
    };
  }
  try {
    return await refresh(uid, forced.jours, forced.horsFenetre, countDirty);
  } finally {
    await meta.set({ appelJusqua: 0 }, { merge: true })
      .catch((e: any) => console.error(`Statistiques : réservation de ${uid} non rendue (expire seule)`, e?.message ?? e));
  }
});

async function refresh(uid: string, forcer: string[], horsFenetre: string[], countDirty: () => Promise<number>) {
  const db = getFirestore();
  const deadline = Date.now() + BUDGET_MS;
  const refaits: string[] = [];
  const erreurs: Failure[] = [];
  /** Jours essayés par l'appel ; jours différés, abandonnés ou en échec (marqueur exclu de `encore`). */
  const tried = new Set<string>();
  const differes = new Set<string>();
  const redo = async (jour: string, snap: FirebaseFirestore.DocumentSnapshot | null) => {
    tried.add(jour);
    try {
      const { rows, luA } = await readDay(uid, jour);
      await writeDay(uid, jour, rows, luA);
    } catch (e: any) {
      console.error(`Statistiques : jour ${jour} non recalculé`, e?.message ?? e);
      erreurs.push(failure(jour, e));
      differes.add(jour);
      await noteFailure(uid, jour, snap).catch((w: any) => console.error(`Statistiques : jour ${jour} non marqué`, w?.message ?? w));
      return;
    }
    refaits.push(jour);
    differes.delete(jour);
    if (!snap?.exists) return;
    await snap.ref.delete({ lastUpdateTime: snap.updateTime! }).catch((e: any) => {
      // FAILED_PRECONDITION ou NOT_FOUND : marqueur reposé depuis (traité au prochain appel) ou déjà supprimé.
      if (e?.code === 9 || e?.code === 5) return;
      console.error(`Statistiques : marqueur du jour ${jour} non supprimé (repris au prochain appel)`, e?.message ?? e);
    });
  };

  // Les plus récents d'abord, triés par Firestore avant la limite : des marqueurs anciens (abandonnés, ou un import
  // d'archives) ne retardent jamais les jours récents.
  const { docs: dirty, plus } = await readDirty(uid, null, MAX_DIRTY);
  for (const d of dirty) {
    if (Date.now() >= deadline) break;
    const jour = String(d.get("jour"));
    const etat = retryState(d.get("echecs"), d.get("dernierEssai"), Date.now());
    if (etat !== "pret") {
      differes.add(jour);
      if (etat === "abandon") {
        erreurs.push({
          jour, erreur: `Jour ${jour} abandonné après ${MAX_FAILURES} échecs : un nouveau combat de ce jour ou un recalcul forcé le relance.`,
        });
      }
      continue;
    }
    await redo(jour, d);
  }

  for (const jour of horsFenetre) {
    erreurs.push({ jour, erreur: `Jour ${jour} ignoré : seuls les ${FORCED_WINDOW_DAYS} derniers jours se recalculent à la demande.` });
  }
  const wanted = forcer.filter((j) => !tried.has(j));
  let allowed = 0;
  if (wanted.length) {
    try {
      allowed = await forcedQuota(uid, wanted.length);
    } catch (e: any) {
      console.error(`Statistiques : plafond des jours forcés de ${uid} illisible`, e?.message ?? e);
      erreurs.push(failure(null, e));
    }
  }
  for (const [i, jour] of wanted.entries()) {
    if (i >= allowed) {
      erreurs.push({ jour, erreur: `Jour ${jour} non recalculé : plafond de ${DAILY_FORCED} jours forcés par jour atteint.` });
      continue;
    }
    if (Date.now() < deadline) {
      let snap: FirebaseFirestore.DocumentSnapshot;
      try {
        snap = await markerRef(uid, jour).get();
      } catch (e: any) {
        console.error(`Statistiques : marqueur du jour ${jour} illisible`, e?.message ?? e);
        erreurs.push(failure(jour, e));
        continue;
      }
      await redo(jour, snap);
      continue;
    }
    await markDay(uid, jour).catch((e: any) => {
      console.error(`Statistiques : jour ${jour} non marqué`, e?.message ?? e);
      erreurs.push(failure(jour, e));
    });
  }

  const r = Date.now() < deadline ? await resume(uid, deadline, erreurs, differes) : { ...(await resumeState(uid)), enErreur: false };
  const reste = await countDirty();
  // MAX_DIRTY marqueurs lus avec d'autres au-delà, tous différés ou abandonnés : l'appel suivant relirait les mêmes,
  // rappeler n'avancerait pas. Reste possible : MAX_DIRTY jours récents abandonnés cachent des jours plus anciens prêts,
  // jusqu'à un nouveau combat ou un recalcul forcé de ces jours récents.
  const bloque = plus && dirty.every((d) => differes.has(String(d.get("jour"))));
  return {
    schema: SCHEMA, refaits, reste, differes: differes.size, reprise: { etat: r.etat, jours: r.jours }, erreurs,
    encore: encoreOf(bloque ? differes.size : reste, differes.size, r.etat, r.enErreur),
  };
}

/** État de la reprise sans la faire avancer (délai de l'appel épuisé). */
async function resumeState(uid: string): Promise<Resume> {
  const m = (await getFirestore().doc(`statsMeta/${uid}`).get()).data() ?? {};
  const r = m.reprise ?? {};
  return { etat: m.schema === SCHEMA && r.etat === "faite" ? "faite" : "en-cours", jours: resumedDays(m) };
}
