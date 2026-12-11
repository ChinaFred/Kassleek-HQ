/**
 * Versions publiées des IA (ADR-003) : source unique de « ce qui est en ligne » sur chaque compte, quel que soit le chemin de
 * déploiement. Les publications du workflow (`data/publications.json` du dépôt d'IA) et celles de HQ (`deployAccount`) vivent
 * dans `publications`, avec leur origine (`hq`, `workflow`, `ticket`). Fonctions pures testées par `test/deployVersions.test.js` ;
 * les lectures GitHub sont passées en paramètre (aucun import de `github.ts` : pas de dépendance circulaire).
 */
import { createHash } from "node:crypto";
import { HttpsError } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";

export type Origin = "hq" | "workflow" | "ticket" | "inconnu";

/** Publication (champs de `publications.json`, plus ceux de HQ). `published_at` en secondes. */
export type Publication = {
  account: string; id: string; commit: string; number?: number | null; subject?: string; message?: string; published_at: number;
  origin?: string; source?: string; actor?: string | null; run_id?: unknown; tag?: unknown; head_commit?: unknown;
  farmerId?: number; deploymentId?: string; rollback_of?: number | null; tickets?: number[];
};

export type Account = { farmerId: number; name: string };

/** Comptes écrits par un déploiement, au plus. */
export const MAX_ACCOUNTS = 10;

const SHA40 = /^[0-9a-f]{40}$/;
const SHORT_SHA = /^[0-9a-f]{7,40}$/;

/**
 * Identifiant Leek Wars d'un document `accounts/{id}`, pris dans l'id du document (celui des identifiants chiffrés), si le
 * compte appartient à `uid` et que son champ `farmerId` concorde ; sinon null : le compte n'est ni lu ni écrit.
 */
export function ownedFarmerId(id: string, data: any, uid: string): number | null {
  const farmerId = Number(id);
  if (data?.ownerUid !== uid || !Number.isInteger(farmerId) || farmerId <= 0 || data?.farmerId !== farmerId) return null;
  return farmerId;
}

// ---------------------------------------------------------------------------------------------------------------------
// Fonctions pures

/**
 * Origine d'une publication : champ `origin` s'il est connu (`inconnu` sinon) ; à défaut, `hq` pour une publication de HQ
 * (`source: "hq"` ou `deploymentId`), `workflow` pour une entrée de `publications.json` d'avant le champ.
 */
export function originOf(p: any): Origin {
  const o = p?.origin;
  if (o === "hq" || o === "workflow" || o === "ticket") return o;
  if (o !== undefined && o !== null) return "inconnu";
  return p?.source === "hq" || typeof p?.deploymentId === "string" ? "hq" : "workflow";
}

/** Clé d'une publication : même compte, même version, même date = même publication, quel que soit l'id de son document. */
export const importKey = (p: any) => `${p?.account}|${p?.id}|${p?.published_at}`;
/**
 * Id du document d'une publication importée par `uid` : `imp-{uid}-{SHA-256 de la clé}`. Le préfixe et l'uid viennent du
 * serveur : le fichier ne peut ni viser le document d'un autre éleveur ni imiter un id de HQ (`hq-…`).
 */
export const importId = (uid: string, p: any) => `imp-${uid}-${createHash("sha256").update(importKey(p), "utf8").digest("hex")}`;
/** Ancien id (`{compte}-{id}`), écrasé à chaque republication d'un même commit. */
export const legacyId = (p: any) => `${p.account}-${p.id}`;

/** Entrées de `publications.json` lues au plus : au-delà, les plus récentes. */
export const MAX_ENTRIES = 4000;
const ACCOUNT_NAME = /^[\w-]{1,100}$/;
const VERSION_ID = /^[\w-]{1,60}$/;
const ISO_DATE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?Z$/;
const TAG = /^leek-[A-Za-z0-9._-]{1,95}$/;
const FILE_ORIGINS = ["workflow", "ticket", "local"];
const CHANGE_KEYS = ["created", "updated", "deleted_files", "deleted_folders"] as const;
const count = (v: unknown): v is number => Number.isSafeInteger(v) && (v as number) >= 0;
const positive = (v: unknown): v is number => Number.isSafeInteger(v) && (v as number) > 0;

/**
 * Entrée de `publications.json` (fichier non fiable : quiconque pousse sur le dépôt d'IA l'écrit) réduite à une liste fixe de
 * champs typés et bornés. Obligatoires : `account`, `id`, `commit` (7 à 40 hexadécimaux), `published_at` ; sinon null. Un
 * champ facultatif mal formé est écarté ; tout autre champ aussi, en particulier ceux que seul le serveur écrit (`source`,
 * `deploymentId`, `farmerId`, `ownerUid`, `rollback_of`). Textes longs tronqués (`subject` 500, `message` 10 000).
 */
export function cleanEntry(p: any): Publication | null {
  if (p === null || typeof p !== "object" || Array.isArray(p)) return null;
  if (typeof p.account !== "string" || !ACCOUNT_NAME.test(p.account) || typeof p.id !== "string" || !VERSION_ID.test(p.id)) return null;
  if (typeof p.commit !== "string" || !SHORT_SHA.test(p.commit) || !count(p.published_at)) return null;
  const out: Record<string, unknown> = { account: p.account, id: p.id, commit: p.commit, published_at: p.published_at };
  if (positive(p.number)) out.number = p.number;
  // Build (46.1 → 1) et numéro d'avant un rangement (47 → 46.1), bornés ; un « rangement » sur lui-même est ignoré.
  if (count(p.build) && p.build <= 100_000) out.build = p.build;
  if (positive(p.former_number) && p.former_number <= 1_000_000 && p.former_number !== p.number) out.former_number = p.former_number;
  if (typeof p.published_at_iso === "string" && ISO_DATE.test(p.published_at_iso)) out.published_at_iso = p.published_at_iso;
  if (typeof p.subject === "string") out.subject = p.subject.slice(0, 500);
  if (typeof p.message === "string") out.message = p.message.slice(0, 10_000);
  if (count(p.committed_at)) out.committed_at = p.committed_at;
  const ch = p.changes;
  if (ch !== null && typeof ch === "object" && !Array.isArray(ch) && CHANGE_KEYS.every((k) => count(ch[k]))) {
    out.changes = Object.fromEntries(CHANGE_KEYS.map((k) => [k, ch[k]]));
  }
  if (typeof p.has_strategy_section === "boolean") out.has_strategy_section = p.has_strategy_section;
  if (FILE_ORIGINS.includes(p.origin)) out.origin = p.origin;
  if (typeof p.actor === "string" && p.actor.trim()) out.actor = p.actor.slice(0, 100);
  if (positive(p.run_id)) out.run_id = p.run_id;
  if (typeof p.tag === "string" && TAG.test(p.tag)) out.tag = p.tag;
  if (typeof p.head_commit === "string" && SHA40.test(p.head_commit)) out.head_commit = p.head_commit;
  if (Array.isArray(p.tickets) && p.tickets.length <= 50 && p.tickets.every(positive)) out.tickets = [...p.tickets];
  return out as Publication;
}

/**
 * Entrées valides de `publications.json`, nettoyées (`cleanEntry`) ; `names` : comptes retenus (null : tous). Au-delà de
 * `max` entrées, seules les plus récentes (`published_at`) sont gardées : `dropped` dit combien sont écartées.
 */
export function fileEntries(raw: unknown, names: Set<string> | null, max = MAX_ENTRIES): { entries: Publication[]; invalid: number; dropped: number } {
  if (!Array.isArray(raw)) throw new Error("publications.json n'est pas une liste");
  let invalid = 0;
  let entries: Publication[] = [];
  for (const p of raw) {
    const clean = cleanEntry(p);
    if (!clean) {
      invalid++;
      continue;
    }
    if (names && !names.has(clean.account)) continue;
    entries.push(clean);
  }
  const dropped = Math.max(0, entries.length - max);
  if (dropped) entries = [...entries].sort((a, b) => a.published_at - b.published_at).slice(dropped);
  return { entries, invalid, dropped };
}

/**
 * Publications de `publications.json` à écrire dans Firestore : celles dont la clé (`importKey`) n'est pas déjà rangée, quel
 * que soit l'id du document existant (ancien `{compte}-{id}` compris), avec leur origine.
 */
export function importPlan(entries: any[], existing: Iterable<string>): any[] {
  const known = new Set(existing);
  const out: any[] = [];
  for (const p of entries) {
    const k = importKey(p);
    if (known.has(k)) continue;
    known.add(k);
    out.push({ ...p, origin: originOf(p) });
  }
  return out;
}

const pubAccount = (p: Publication, accounts: Account[]): number | null => {
  if (Number.isInteger(p.farmerId)) return accounts.some((a) => a.farmerId === p.farmerId) ? p.farmerId! : null;
  return accounts.find((a) => a.name === p.account)?.farmerId ?? null;
};

/** Publication la plus récente de chaque compte (par `farmerId` si la publication le porte, sinon par nom). */
export function latestByAccount(accounts: Account[], pubs: Publication[]): Map<number, Publication> {
  const out = new Map<number, Publication>();
  for (const p of pubs) {
    if (typeof p?.commit !== "string" || !Number.isFinite(p?.published_at)) continue;
    const id = pubAccount(p, accounts);
    if (id === null) continue;
    const cur = out.get(id);
    if (!cur || p.published_at >= cur.published_at) out.set(id, p);
  }
  return out;
}

const lineOf = (message: unknown, label: RegExp) =>
  typeof message === "string" ? message.split("\n").map((l) => label.exec(l)?.[1]?.trim()).find((v) => !!v) ?? null : null;
/** Ligne « Version: » du message, sinon le sujet. */
export const titleOf = (p: Publication) => String(lineOf(p.message, /^Version[ \t]*:(.*)$/) ?? p.subject ?? "").slice(0, 300);
const strategyOf = (p: Publication) => lineOf(p.message, /^Strat[eé]gie[ \t]*:(.*)$/)?.slice(0, 1000) ?? null;
const numberOf = (p: Publication | undefined | null) => (p && Number.isInteger(p.number) ? (p.number as number) : null);
/** Build d'une publication (46.1 → 1), 0 sans. */
export const buildOf = (p: Publication | undefined | null): number => {
  const b = (p as any)?.build;
  return Number.isSafeInteger(b) && b > 0 && b <= 100_000 ? b : 0;
};

/** Vue d'une publication pour l'app : numéro, commit, titre, date, origine, auteur et liens. `repo` : dépôt d'IA (lien du run). */
export function pubView(p: Publication, repo: string) {
  const runId = typeof p.run_id === "number" || typeof p.run_id === "string" ? String(p.run_id) : "";
  const tag = typeof p.tag === "string" && /^[\w.-]{1,100}$/.test(p.tag) ? p.tag : null;
  return {
    numero: numberOf(p), build: buildOf(p), commit: p.commit, sha7: p.commit.slice(0, 7), titre: titleOf(p), publishedAt: p.published_at,
    origin: originOf(p), actor: typeof p.actor === "string" ? p.actor.slice(0, 100) : null,
    ...(tag ? { tag } : {}),
    ...(typeof p.deploymentId === "string" ? { deploymentId: p.deploymentId } : {}),
    ...(/^\d{1,20}$/.test(runId) ? { runUrl: `https://github.com/${repo}/actions/runs/${runId}` } : {}),
    ...(Number.isInteger(p.rollback_of) ? { rollbackOf: p.rollback_of } : {}),
    ...(Array.isArray(p.tickets) && p.tickets.length ? { tickets: p.tickets.filter((t) => Number.isSafeInteger(t)).slice(0, 50) } : {}),
  };
}

/** Déploiement par HQ résumé : id, date (ms), numéro, et état de chaque compte. */
export type DeploySummary = { id: string; createdAt: number; numero: number | null; build?: number; comptes: Record<string, { etat?: string; erreur?: string | null }> };

/**
 * Ce qui est en ligne sur chaque compte : sa publication la plus récente (toutes origines), et l'état du dernier déploiement
 * par HQ qui l'a visé s'il n'a pas fini `ok` (partiel, échec, en cours).
 */
export function accountsOnline(accounts: Account[], pubs: Publication[], deployments: DeploySummary[], repo: string) {
  const latest = latestByAccount(accounts, pubs);
  const deps = [...deployments].sort((a, b) => b.createdAt - a.createdAt);
  return accounts.map((a) => {
    const p = latest.get(a.farmerId);
    const dep = deps.find((d) => d.comptes?.[String(a.farmerId)]);
    const c = dep?.comptes[String(a.farmerId)];
    const deploiementHq = dep && c && c.etat !== "ok"
      ? { id: dep.id, numero: dep.numero, build: dep.build ?? 0, etat: String(c.etat ?? "?"), erreur: typeof c.erreur === "string" ? c.erreur : null, createdAt: dep.createdAt }
      : null;
    const base = p
      ? pubView(p, repo)
      : { numero: null, commit: null, sha7: null, titre: null, publishedAt: null, origin: "inconnu" as Origin, actor: null };
    return { farmerId: a.farmerId, name: a.name, ...base, deploiementHq };
  });
}

/**
 * Commit (40 caractères) de la version `numero` : celui de sa publication la plus récente, sinon celui que le compteur de HQ
 * a numéroté (le plus petit, si plusieurs commits aux sources identiques partagent ce numéro). Null : version inconnue.
 */
export function resolveVersion(numero: number, pubs: Publication[], counterNumbers: Record<string, number> | null | undefined): string | null {
  const pub = pubs.filter((p) => p.number === numero && SHA40.test(String(p.commit))).sort((a, b) => b.published_at - a.published_at)[0];
  if (pub) return pub.commit;
  return Object.entries(counterNumbers ?? {}).filter(([c, n]) => n === numero && SHA40.test(c)).map(([c]) => c).sort()[0] ?? null;
}

/**
 * Retour arrière : pour chaque compte visé, numéro remplacé s'il est plus récent que la cible (`numero`) et d'un autre commit.
 * `retour` si au moins un compte recule ; `versionRemplacee` : le plus grand numéro remplacé. Cible sans numéro : aucun retour.
 */
export function rollbackPlan(
  target: { numero: number | null; commit: string }, online: Map<number, Publication>, farmerIds: number[],
): { retour: boolean; versionRemplacee: number | null; parCompte: Record<string, number | null> } {
  const parCompte: Record<string, number | null> = {};
  for (const id of farmerIds) {
    const p = online.get(id);
    const n = numberOf(p);
    parCompte[String(id)] = target.numero !== null && p && n !== null && n > target.numero && p.commit.slice(0, 7) !== target.commit.slice(0, 7)
      ? n : null;
  }
  const replaced = Object.values(parCompte).filter((n): n is number => n !== null);
  return { retour: replaced.length > 0, versionRemplacee: replaced.length ? Math.max(...replaced) : null, parCompte };
}

/**
 * Refus lié aux contrôles GitHub (checks) d'un commit, ou null. `retourPublie` : retour arrière vers une version déjà publiée
 * par l'éleveur (décision de l'éleveur) ; seul un contrôle rouge bloque, ou des contrôles illisibles (rien ne prouve qu'ils
 * ne sont pas rouges) ; l'absence de contrôle et des contrôles en cours ne bloquent pas. Toute autre cible (nouvelle version,
 * redéploiement de la version en ligne, ticket) : contrôles verts exigés.
 */
export function checksRefusal(etat: string, message: string | undefined, retourPublie: boolean): string | null {
  if (retourPublie) {
    if (etat === "rouge") return "Checks GitHub en échec sur ce commit : HQ ne le redéploie pas.";
    if (etat === "illisible") return message ?? "Checks GitHub illisibles : HQ ne redéploie pas un commit dont il ne voit pas les checks.";
    return null;
  }
  switch (etat) {
    case "vert": return null;
    case "rouge": return "Checks GitHub en échec sur ce commit : HQ ne le déploie pas.";
    case "en_cours": return "Checks GitHub encore en cours sur ce commit : attends leur fin.";
    case "aucun": return "Aucun check GitHub sur ce commit : HQ ne déploie qu'un commit aux checks verts.";
    default: return message ?? "Checks GitHub illisibles : HQ ne déploie qu'un commit aux checks verts.";
  }
}

/**
 * Comptes visés (`comptes` de `startDeploy`/`previewDeploy`) : absent, tous les comptes de l'appelant ; sinon une liste de 1 à
 * `max` identifiants distincts, tous parmi `owned`. Forme invalide ou compte étranger : refus.
 */
export function parseAccounts(raw: unknown, owned: number[], max: number): number[] {
  if (raw === undefined || raw === null) return [...owned];
  const bad = (why: string) => new HttpsError("invalid-argument", `Comptes refusés : ${why}.`);
  if (!Array.isArray(raw) || raw.length === 0) throw bad("liste non vide attendue");
  if (raw.length > max) throw bad(`${max} comptes au plus`);
  const out: number[] = [];
  for (const v of raw) {
    if (!Number.isSafeInteger(v) || (v as number) <= 0) throw bad("identifiant de compte invalide");
    if (out.includes(v as number)) throw bad("compte en double");
    if (!owned.includes(v as number)) throw bad("compte inconnu");
    out.push(v as number);
  }
  return out.sort((a, b) => a - b);
}

/** Numéro de version demandé (`version`) : entier positif, ou null s'il est absent. */
export function parseVersion(raw: unknown): number | null {
  if (raw === undefined || raw === null || raw === "") return null;
  if (!Number.isSafeInteger(raw) || (raw as number) <= 0) throw new HttpsError("invalid-argument", "Version attendue : entier positif.");
  return raw as number;
}

/**
 * Versions publiées, de la plus récente à la plus ancienne : numéro, commit (de la publication la plus récente), titre, ligne
 * Stratégie:, première et dernière publication, origines, comptes où elle est en ligne. Publications sans numéro ignorées.
 */
export function versionsList(pubs: Publication[], accounts: Account[]) {
  const online = latestByAccount(accounts, pubs);
  // Une ligne par numéro et build (46, 46.1…), de la plus récente à la plus ancienne.
  const groups = new Map<string, { numero: number; build: number; list: Publication[] }>();
  for (const p of pubs) {
    const n = numberOf(p);
    if (n === null || typeof p.commit !== "string" || !Number.isFinite(p.published_at)) continue;
    const key = `${n}.${buildOf(p)}`;
    const g = groups.get(key) ?? { numero: n, build: buildOf(p), list: [] };
    g.list.push(p);
    groups.set(key, g);
  }
  return [...groups.values()].sort((a, b) => b.numero - a.numero || b.build - a.build).map(({ numero, build, list }) => {
    const sorted = [...list].sort((a, b) => a.published_at - b.published_at);
    const last = sorted[sorted.length - 1];
    return {
      numero, build, commit: last.commit, sha7: last.commit.slice(0, 7), titre: titleOf(last), strategie: strategyOf(last),
      firstPublishedAt: sorted[0].published_at, lastPublishedAt: last.published_at,
      origins: [...new Set(sorted.map(originOf))],
      comptesEnLigne: accounts.filter((a) => {
        const p = online.get(a.farmerId);
        return numberOf(p) === numero && buildOf(p) === build;
      }).map((a) => a.farmerId),
    };
  });
}

// ---------------------------------------------------------------------------------------------------------------------
// Firestore

/** Comptes Leek Wars de `uid` (vérifiés par `ownedFarmerId`), par identifiant croissant. */
export async function accountsOf(uid: string): Promise<Account[]> {
  return (await getFirestore().collection("accounts").where("ownerUid", "==", uid).get()).docs
    .map((d) => ({ farmerId: ownedFarmerId(d.id, d.data(), uid), name: String(d.get("name") ?? d.id) }))
    .filter((a): a is Account => a.farmerId !== null)
    .sort((a, b) => a.farmerId - b.farmerId);
}

/**
 * Publications de `uid` : les siennes (`ownerUid`, déploiements par HQ et publications importées), plus, pour l'administrateur,
 * les anciennes copiées de `publications.json` sans propriétaire. Un fork partage les commits de son modèle : sans ce filtre,
 * un combat prendrait le numéro de version d'un autre éleveur.
 */
export async function publicationsOf(uid: string): Promise<Publication[]> {
  const db = getFirestore();
  const adminUid = (await db.doc("config/admin").get()).get("uid");
  const own = (await db.collection("publications").where("ownerUid", "==", uid).get()).docs;
  // Anciens documents sans propriétaire, administrateur seul. Firestore ne sait pas chercher un champ absent : la requête
  // ne trouve que `ownerUid: null` ; `importPublications` et `scripts/migrate-owner.js` posent `ownerUid` sur les autres.
  const legacy = uid === adminUid ? (await db.collection("publications").where("ownerUid", "==", null).get()).docs : [];
  return [...own, ...legacy].map((d) => d.data() as Publication)
    .filter((p) => typeof p.commit === "string" && typeof p.published_at === "number");
}

/**
 * Copie dans `publications` les entrées nettoyées (`fileEntries`) de `publications.json` pas encore rangées pour `uid` (clé
 * `importKey`, quel que soit l'id du document existant : anciens `{compte}-{id}` et `{compte}-{id}-{date}` compris), sous
 * l'id `importId(uid, …)`. Une entrée déjà rangée sous l'ancien id `{compte}-{id}` sans propriétaire est réécrite, nettoyée,
 * avec `ownerUid` au lieu d'être doublée ; le document d'un autre propriétaire n'est jamais touché. Rend les publications de
 * `uid` à jour.
 */
export async function importPublications(uid: string, entries: Publication[]): Promise<Publication[]> {
  const db = getFirestore();
  await renumbered(uid, entries);
  const existing = await publicationsOf(uid);
  const todo = importPlan(entries, existing.map(importKey));
  if (!todo.length) return existing;
  const olds = await db.getAll(...todo.map((p) => db.doc(`publications/${legacyId(p)}`)));
  const news = await db.getAll(...todo.map((p) => db.doc(`publications/${importId(uid, p)}`)));
  const added: Publication[] = [];
  for (let i = 0; i < todo.length; i += 400) {
    const batch = db.batch();
    todo.slice(i, i + 400).forEach((p, j) => {
      const old = olds[i + j];
      const legacy = old.exists && old.get("published_at") === p.published_at && old.get("ownerUid") == null;
      if (legacy) batch.set(old.ref, { ...p, ownerUid: uid });
      // Déjà rangée sous cet id (même éleveur, même clé) : rien à écrire.
      else if (!news[i + j].exists) batch.set(news[i + j].ref, { ...p, ownerUid: uid });
      added.push(p);
    });
    await batch.commit();
  }
  return [...existing, ...added];
}

/** Champs de numérotation d'une publication, comparés pour reporter un rangement fait après coup (47 → 46.1). */
const numbering = (p: any) => ({
  number: positive(p?.number) ? p.number : null, build: count(p?.build) ? p.build : 0,
  former_number: positive(p?.former_number) ? p.former_number : null,
});

/**
 * Report dans Firestore d'un changement de numéro d'une publication déjà rangée (même clé `importKey`) : `number`, `build`,
 * `former_number` seuls. Documents de `uid` seulement (les siens, et les anciens sans propriétaire pour l'administrateur,
 * comme `publicationsOf`). Rend le nombre de publications mises à jour.
 */
async function renumbered(uid: string, entries: Publication[]): Promise<number> {
  const db = getFirestore();
  const wanted = new Map(entries.map((p) => [importKey(p), numbering(p)]));
  const adminUid = (await db.doc("config/admin").get()).get("uid");
  const own = (await db.collection("publications").where("ownerUid", "==", uid).get()).docs;
  const legacy = uid === adminUid ? (await db.collection("publications").where("ownerUid", "==", null).get()).docs : [];
  const changes = [...own, ...legacy].flatMap((d) => {
    const w = wanted.get(importKey(d.data()));
    const cur = numbering(d.data());
    return w && JSON.stringify(w) !== JSON.stringify(cur) ? [{ ref: d.ref, w }] : [];
  });
  for (let i = 0; i < changes.length; i += 400) {
    const batch = db.batch();
    for (const c of changes.slice(i, i + 400)) batch.update(c.ref, c.w);
    await batch.commit();
  }
  return changes.length;
}

/** Vrai si l'erreur dit que le fichier n'existe pas (404 de GitHub aux deux emplacements). */
const notFound = (e: any) => /\(404\)/.test(String(e?.message ?? ""));

/** Avertissement quand `publications.json` dépasse `MAX_ENTRIES` entrées. */
export const truncatedWarning = (dropped: number) =>
  `Historique data/publications.json trop long : seules les ${MAX_ENTRIES} publications les plus récentes sont lues (${dropped} écartées).`;

/**
 * Entrées nettoyées de `publications.json` du dépôt d'IA (`read`), réduites aux comptes de l'appelant sauf pour
 * l'administrateur (son dépôt n'a que les siens ; un fork garde ceux de son modèle). Fichier absent : liste vide (éleveur sans
 * workflow). Autre échec : erreur. `avertissement` : fichier tronqué aux plus récentes.
 */
export async function readFileEntries(
  read: () => Promise<unknown>, admin: boolean, accounts: Account[],
): Promise<{ entries: Publication[]; avertissement: string | null }> {
  let raw: unknown;
  try {
    raw = await read();
  } catch (e: any) {
    if (notFound(e)) return { entries: [], avertissement: null };
    throw e;
  }
  const { entries, invalid, dropped } = fileEntries(raw, admin ? null : new Set(accounts.map((a) => a.name)));
  if (invalid) console.warn(`publications.json : ${invalid} entrée(s) illisible(s) ignorée(s)`);
  if (dropped) console.warn(`publications.json : ${dropped} entrée(s) les plus anciennes écartées (${MAX_ENTRIES} au plus)`);
  return { entries, avertissement: dropped ? truncatedWarning(dropped) : null };
}

/**
 * Publications de `uid` à jour : relit `publications.json` (sans attendre l'archivage) et importe les nouvelles. Lecture
 * impossible : publications déjà rangées, et `erreur` dit pourquoi (journalisée) ; fichier tronqué : `erreur` le dit aussi.
 */
export async function syncPublications(uid: string, admin: boolean, accounts: Account[], read: () => Promise<unknown>) {
  try {
    const { entries, avertissement } = await readFileEntries(read, admin, accounts);
    return { pubs: await importPublications(uid, entries), entries: entries as Publication[] | null, erreur: avertissement };
  } catch (e: any) {
    console.error("Publications : publications.json non relu", e?.message ?? e);
    return {
      pubs: await publicationsOf(uid), entries: null as any[] | null,
      erreur: "Historique data/publications.json illisible : les publications du workflow peuvent manquer.",
    };
  }
}

/** Déploiements par HQ de `uid`, résumés (id, date, numéro, état des comptes). */
export async function deploymentsOf(uid: string): Promise<DeploySummary[]> {
  const snap = await getFirestore().collection("deployments").where("ownerUid", "==", uid).select("createdAt", "numero", "comptes").get();
  return snap.docs.map((d) => {
    const comptes: DeploySummary["comptes"] = {};
    for (const [k, c] of Object.entries((d.get("comptes") ?? {}) as Record<string, any>)) comptes[k] = { etat: c?.etat, erreur: c?.erreur ?? null };
    const b = d.get("build");
    return {
      id: d.id, createdAt: d.get("createdAt")?.toMillis?.() ?? 0, numero: Number.isInteger(d.get("numero")) ? d.get("numero") : null,
      build: Number.isSafeInteger(b) && b > 0 ? b : 0, comptes,
    };
  });
}
