import { createHash, timingSafeEqual } from "node:crypto";
import { gzipSync } from "node:zlib";
import { onRequest } from "firebase-functions/v2/https";
import { defineSecret } from "firebase-functions/params";
import { getFirestore } from "firebase-admin/firestore";
import { publicationsOf } from "./archive";
import { loadRaw } from "./rawStore";
import { archivedFight } from "./engineProbe";

/**
 * Export en lecture seule des combats rangés des comptes de l'administrateur (`config/admin`, écrit par le workflow),
 * pour la session de développement de son IA (banc de rejeu, analyses) : jamais ceux des autres membres. Adresse : `https://leekwars-ais-prod.web.app/api/export` (réécriture Hosting). Jeton fixe `EXPORT_TOKEN`
 * (Secret Manager, créé par le workflow de déploiement) en `Authorization: Bearer`. Requêtes (GET) :
 * - `?list=1[&since=<date unix>][&version=<N>][&after=<id>][&tests=0|only]` : combats rangés (id, date, type, contexte, fermiers
 *   dont le journal est rangé, version, `test` : combat de test), du plus ancien au plus récent ; `tests=0` écarte les combats de
 *   test, `tests=only` ne garde qu'eux ; par pages de 2 000 lus ; `next` : id à passer en `after` pour la
 *   page suivante (absent sur la dernière) ;
 *   les combats du tournoi d'IA (`tournoi: true`, IA figée) sont écartés, sauf `tournois=1` (avec les autres) ou `tournois=only` ;
 * - `?tournois=1[&round=<manche>][&after=<clé>]` : combats du tournoi d'IA de l'administrateur (`aiTournamentFights` : id, compte,
 *   manche, mode, nuit, résultat, adversaire, `detail` : « ok » quand détail et journal sont rangés et lisibles par `?fights=`),
 *   par pages de 2 000 ; `next` : clé à passer en `after` ;
 * - `?fights=<id>,<id>…` (5 au plus) : par combat, `fight` (`fight/get`) et `logs` (`{fermier: fight/get-logs}`) tels que
 *   Leek Wars les rend, `meta`, la version, et `folders` : les dossiers de l'archive Garden (`<id>`, puis `<id>--<fermier>` pour
 *   un second de nos comptes), chacun avec `logs` (contenu de `logs.json`) et `meta` (contenu de `meta.json`). Le détail est
 *   celui de la première lecture (`fetched_at`) : talents et vues de ce moment-là. Un combat de test porte `test: true`, aussi
 *   dans `meta` et dans le `meta` de chaque dossier ;
 * - `?classements=1` : classements du tournoi d'IA de l'administrateur (`aiTournamentResults` : une ligne par compte, manche et nuit
 *   classée, avec rang, participants, victoires, nuls, défaites, score, talent, IA inscrite ; `aiTournamentGeneral` : points et
 *   places par semaine ; `jeu` : tournois du jeu de chaque poireau, éleveur et composition, `classicTournaments`) ;
 * - `?publications=1` : publications (champs de `publications.json`) ;
 * - `?probes=1` : les 5 dernières exécutions du moteur de l'administrateur (`engineProbes` : sonde ou contrôle de la campagne),
 *   champs de résultat seulement (`probeExport`) : ni adresse signée, ni code d'IA, ni nom d'exécution ;
 * - `?inventory=1` : par compte de l'administrateur, le stock rangé par la dernière synchro (`accounts.inventory` : armes, puces et
 *   composants non équipés, par `template` et quantité), les habs, les équipements nommés et la date du relevé (`inventoryExport`) :
 *   ni identifiant, ni jeton. Plus le capital libre de chacun de ses poireaux à la dernière synchro (`leeks`, `leekCapitalExport`),
 *   absent de `leek/get` public.
 * Réponse JSON, compressée si le client l'accepte.
 */
export const EXPORT_TOKEN = defineSecret("EXPORT_TOKEN");

const MAX_FIGHTS = 5;
const MAX_LIST = 2000;

/** Jeton comparé en temps constant, sur l'empreinte SHA-256 (même longueur quel que soit le texte reçu). */
function authorized(header: string | undefined): boolean {
  const token = EXPORT_TOKEN.value();
  const given = /^Bearer (.+)$/.exec(header ?? "")?.[1] ?? "";
  if (token.length < 32) return false;
  const h = (s: string) => createHash("sha256").update(s, "utf8").digest();
  return timingSafeEqual(h(given), h(token));
}

const PROBE_FIELDS = ["mode", "leekId", "leekName", "status", "error", "sha7", "repo", "plafonds", "taches", "mesures", "controle", "variante", "builds", "variantes", "combats", "plan", "config", "tournoi", "delaiMs", "version", "graines", "commit", "archives"] as const;
const millis = (v: any): number | null => (typeof v?.toMillis === "function" ? v.toMillis() : null);

/** Exécution du moteur telle qu'elle sort de l'export : résultat et plan (clé, adversaire, camp, variante), dates en millisecondes. */
export function probeExport(id: string, d: Record<string, any>) {
  const out: Record<string, unknown> = { id, createdAt: millis(d.createdAt), launchedAt: millis(d.launchedAt), endedAt: millis(d.endedAt) };
  for (const k of PROBE_FIELDS) out[k] = d[k] ?? null;
  // Tournoi : plan ([clé, build, profil, adversaire, graine]) et combats ([clé, vainqueur n/e/l, tours, marge, ms, échec]) rangés en JSON.
  for (const [k, field] of [["planTournoi", "planJson"], ["combatsTournoi", "combatsJson"]]) {
    if (typeof d[field] !== "string") continue;
    try {
      out[k] = JSON.parse(d[field]);
    } catch {
      out[k] = null;
    }
  }
  return out;
}

/** Stock d'un compte tel qu'il sort de l'export : champs choisis un à un, jamais le document entier (il porte les identifiants chiffrés). */
export function inventoryExport(d: Record<string, any>) {
  const inv = d.inventory ?? null;
  return {
    farmerId: Number(d.farmerId), name: d.name ?? null, habs: typeof d.habs === "number" ? d.habs : null,
    inventoryAt: millis(d.inventoryAt), inventoryError: d.inventoryError ?? null,
    weapons: inv?.weapons ?? null, chips: inv?.chips ?? null, components: inv?.components ?? null,
    loadouts: d.loadouts ?? null,
  };
}

/** Capital libre d'un poireau à la dernière synchro (`leeks/{id}`), sans aucun autre champ. null : inconnu (synchro sans session). */
export function leekCapitalExport(d: Record<string, any>) {
  return {
    id: Number(d.id), name: d.name ?? null, farmerId: Number(d.farmerId),
    capital: typeof d.capital === "number" ? d.capital : null, syncedAt: millis(d.syncedAt),
  };
}

const versionOf = (v: any) =>
  v && typeof v.commit === "string" ? { number: Number.isInteger(v.number) ? v.number : null, commit: v.commit, title: v.version ?? v.subject ?? null } : null;

export const exportFights = onRequest(
  { secrets: [EXPORT_TOKEN], invoker: "public", maxInstances: 2, concurrency: 1, memory: "512MiB", timeoutSeconds: 60 },
  async (req, res) => {
    res.set("Cache-Control", "private, no-store");
    if (req.method !== "GET") {
      res.status(405).json({ error: "GET seulement" });
      return;
    }
    if (!authorized(req.get("authorization"))) {
      console.warn(`Export : jeton refusé (${req.ip})`);
      res.status(401).json({ error: "Jeton absent ou refusé" });
      return;
    }
    const db = getFirestore();
    let body: unknown;
    try {
      const adminUid = (await db.doc("config/admin").get()).get("uid");
      if (typeof adminUid !== "string") {
        res.status(503).json({ error: "Administrateur inconnu : relancer le workflow de déploiement" });
        return;
      }
      // Fermiers de l'administrateur : seuls leurs combats et leurs journaux sortent.
      const accounts = (await db.collection("accounts").where("ownerUid", "==", adminUid).get()).docs;
      const names = new Map(accounts.map((d) => [Number(d.get("farmerId")), String(d.get("name"))]));
      if (req.query.inventory) {
        const farmerIds = accounts.map((d) => Number(d.get("farmerId"))).filter(Number.isFinite).slice(0, 30);
        const leeks = farmerIds.length ? (await db.collection("leeks").where("farmerId", "in", farmerIds).get()).docs : [];
        body = { accounts: accounts.map((d) => inventoryExport(d.data())), leeks: leeks.map((d) => leekCapitalExport(d.data())) };
      } else if (req.query.publications) {
        // Publications de l'administrateur seulement : celles des autres membres (déploiements par HQ) ne sortent pas.
        body = { publications: (await publicationsOf(adminUid)).sort((a, b) => (a.published_at ?? 0) - (b.published_at ?? 0)) };
      } else if (req.query.probe) {
        // Combat archivé d'une exécution du moteur de l'administrateur : déroulé et journaux (`?probe=<id>&combat=<clé>`).
        const id = String(req.query.probe), cle = String(req.query.combat ?? "");
        const doc = /^[A-Za-z0-9]{10,40}$/.test(id) ? await db.doc(`engineProbes/${id}`).get() : null;
        const combat = doc?.exists && doc.get("ownerUid") === adminUid ? await archivedFight(id, cle) : null;
        if (!combat) {
          res.status(404).json({ error: "Combat non archivé" });
          return;
        }
        body = { probe: id, cle, combat };
      } else if (req.query.probes) {
        // Sans orderBy : aucun index composite (filtre ownerUid seul), tri ici.
        const docs = (await db.collection("engineProbes").where("ownerUid", "==", adminUid).get()).docs
          .sort((a, b) => (millis(b.get("createdAt")) ?? 0) - (millis(a.get("createdAt")) ?? 0)).slice(0, 5);
        body = { probes: docs.map((d) => probeExport(d.id, d.data())) };
      } else if (req.query.classements) {
        // Classements du tournoi d'IA de l'administrateur, semaine après semaine (`aiTournamentResults`, `aiTournamentGeneral`).
        const pick = (d: FirebaseFirestore.QueryDocumentSnapshot, keys: string[]) => Object.fromEntries(keys.map((k) => [k, d.get(k) ?? null]));
        const [results, general, classic] = await Promise.all(["aiTournamentResults", "aiTournamentGeneral", "classicTournaments"].map((c) => db.collection(c).where("ownerUid", "==", adminUid).limit(MAX_LIST).get()));
        body = {
          results: results.docs.filter((d) => !d.get("absent")).map((d) => pick(d, ["farmerId", "farmerName", "weekId", "week", "roundId", "round", "mode", "modeName", "night", "final", "position", "participants", "fights", "wins", "draws", "losses", "score", "talent", "ops", "ai"])),
          jeu: classic.docs.map((d) => pick(d, ["kind", "entityId", "entityName", "farmerId", "tournamentId", "date", "rounds", "wins", "stage", "done"])),
          general: general.docs.map((d) => pick(d, ["farmerId", "farmerName", "weekId", "week", "finished", "position", "participants", "total", "places", "points", "computed"])),
        };
      } else if (req.query.tournois && !req.query.list) {
        let query = db.collection("aiTournamentFights").where("ownerUid", "==", adminUid);
        const round = Number(req.query.round);
        if (Number.isInteger(round) && round > 0) query = query.where("roundId", "==", round);
        query = query.orderBy("__name__");
        const after = String(req.query.after ?? "");
        if (/^\d{1,12}-\d{1,12}$/.test(after)) query = query.startAfter(after);
        const snap = await query.limit(MAX_LIST).get();
        const more = snap.size === MAX_LIST;
        body = {
          fights: snap.docs.map((d) => ({
            id: d.get("id"), farmerId: d.get("farmerId"), account: d.get("farmerName") ?? null, week: d.get("week") ?? null,
            roundId: d.get("roundId"), mode: d.get("mode"), night: d.get("night"), date: d.get("date"),
            result: d.get("result"), opponent: d.get("opponent") ?? null, detail: d.get("detail"),
          })),
          truncated: more, ...(more ? { next: snap.docs[snap.size - 1].id } : {}),
        };
      } else if (req.query.list) {
        const tournois = String(req.query.tournois ?? "");
        const since = Number(req.query.since ?? 0) || 0;
        const wanted = req.query.version != null ? Number(req.query.version) : null;
        const tests = String(req.query.tests ?? "");
        let query = db.collection("fightRaw").where("date", ">=", since).orderBy("date");
        const after = Number(req.query.after);
        if (Number.isInteger(after) && after > 0) {
          const cursor = await db.doc(`fightRaw/${after}`).get();
          if (!cursor.exists) {
            res.status(400).json({ error: "Curseur after inconnu" });
            return;
          }
          query = query.startAfter(cursor);
        }
        const snap = await query.limit(MAX_LIST).select("id", "date", "type", "context", "logsFarmers", "test", "testInfo", "tournoi").get();
        const summaries = snap.empty ? [] : await db.getAll(...snap.docs.map((d) => db.doc(`fights/${d.id}`)), { fieldMask: ["aiVersion", "ownerUid"] });
        const fights = snap.docs.map((d, i) => ({
          id: d.get("id"), date: d.get("date"), type: d.get("type"), context: d.get("context"),
          logsFarmers: ((d.get("logsFarmers") ?? []) as number[]).filter((f) => names.has(f)),
          // Combat de test : pas de résumé dans `fights`, version et propriétaire lus dans sa marque.
          version: versionOf(summaries[i]?.get("aiVersion") ?? d.get("testInfo")?.aiVersion),
          owner: summaries[i]?.get("ownerUid") ?? d.get("testInfo")?.ownerUid,
          test: d.get("test") === true,
          tournoi: d.get("tournoi") === true,
        }))
          .filter((f) => (tournois === "only" ? f.tournoi : tournois === "1" ? true : !f.tournoi))
          .filter((f) => f.owner === adminUid || f.logsFarmers.length > 0)
          .filter((f) => (tests === "0" ? !f.test : tests === "only" ? f.test : true))
          .filter((f) => wanted == null || f.version?.number === wanted)
          .map(({ owner, ...f }) => f);
        const more = snap.size === MAX_LIST;
        body = { fights, truncated: more, ...(more ? { next: snap.docs[snap.size - 1].id } : {}) };
      } else if (req.query.fights) {
        const ids = String(req.query.fights).split(",").map(Number).filter((n) => Number.isInteger(n) && n > 0);
        if (!ids.length || ids.length > MAX_FIGHTS) {
          res.status(400).json({ error: `De 1 à ${MAX_FIGHTS} identifiants de combat` });
          return;
        }
        const fights = [];
        for (const id of ids) {
          const [raw, summary] = await Promise.all([loadRaw(id), db.doc(`fights/${id}`).get()]);
          const farmers = Object.keys(raw?.logs ?? {}).map(Number).filter((f) => names.has(f));
          // Combat du tournoi d'IA rangé sans journal : pas de résumé dans `fights`, propriétaire lu dans sa ligne de tournoi.
          const owner: unknown = summary.get("ownerUid") ?? raw?.testInfo?.ownerUid
            ?? (raw && !farmers.length && !(await db.collection("aiTournamentFights").where("ownerUid", "==", adminUid).where("id", "==", id).limit(1).get()).empty ? adminUid : undefined);
          if (!raw || (owner !== adminUid && !farmers.length)) {
            fights.push({ id, missing: true });
            continue;
          }
          // Dossiers de l'archive Garden : le fermier du résumé d'abord, puis les autres en `<id>--<fermier>`.
          const main = Number(summary.get("farmerId") ?? raw.testInfo?.farmerId);
          const test = raw.test ? { test: true } : {};
          const order = [...farmers].sort((a, b) => Number(b === main) - Number(a === main));
          const fetchedAt = raw.savedAt ? Math.floor(Date.parse(raw.savedAt) / 1000) : null;
          const folders = order.map((f, i) => ({
            folder: i === 0 ? String(id) : `${id}--${f}`, logs: raw.logs[String(f)],
            meta: { fight_id: id, date: raw.fight?.date ?? null, account: names.get(f) ?? null, farmer_id: f, fetched_at: fetchedAt, logs_status: "ok", ...test },
          }));
          fights.push({
            id, fight: raw.fight, logs: Object.fromEntries(farmers.map((f) => [String(f), raw.logs[String(f)]])), folders,
            meta: {
              fight_id: id, date: raw.fight?.date ?? null, farmer_ids: farmers, accounts: farmers.map((f) => names.get(f) ?? null),
              fetched_at: raw.savedAt, logs_status: farmers.length ? "ok" : "absent", ...test,
            },
            version: versionOf(summary.get("aiVersion") ?? raw.testInfo?.aiVersion), ...test,
          });
        }
        body = { fights };
      } else {
        res.status(400).json({ error: "Paramètre attendu : list, fights, tournois, publications ou probes" });
        return;
      }
    } catch (e) {
      console.error("Export des combats impossible", e);
      res.status(500).json({ error: "Export impossible" });
      return;
    }
    const json = Buffer.from(JSON.stringify(body), "utf8");
    res.set("Content-Type", "application/json; charset=utf-8");
    if (/\bgzip\b/.test(req.get("accept-encoding") ?? "")) {
      res.set("Content-Encoding", "gzip").send(gzipSync(json));
    } else {
      res.send(json);
    }
  },
);
