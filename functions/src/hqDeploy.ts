/**
 * Déploiement des IA par HQ (ADR-003), étape 1 : aperçu à blanc. Lit un commit du dépôt d'IA de l'appelant et, pour chacun
 * de ses comptes Leek Wars, compare `src/**\/*.ts` aux IA du site. Aucune écriture, ni sur Leek Wars ni dans le dépôt.
 * Logique de comparaison reprise de `scripts/deploy/` du dépôt d'IA (`planDeployment`, `getLocalAis`), cas partagés dans
 * `functions/test/fixtures/deploy-plan.json`.
 */
import { isUtf8 } from "node:buffer";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";
import { requireMember } from "./access";
import { ACCOUNTS_KEY } from "./crypto";
import { LEEKWARS_GITHUB_TOKEN, Repo, enc, gh, quota, requireRepo, strategy } from "./github";
import { lwAuth } from "./session";
import { toHttps } from "./fights";

// ---------------------------------------------------------------------------------------------------------------------
// Fonctions pures (testées par test/hqDeploy.test.js)

/** Entrée de `git/trees?recursive=1`. */
export type TreeEntry = { path: string; type: string; mode?: string; sha?: string; size?: number };
/** IA du dépôt : chemin sur le site (racine = `src/`), chemin dans le dépôt, blob Git et sa taille en octets (arbre Git). */
export type LocalFile = { path: string; src: string; blob: string; size: number };
export type Local = { folders: string[]; files: LocalFile[] };
export type Remote = { folders: string[]; files: string[] };
export type Plan = {
  creerDossiers: string[]; creer: string[]; maj: string[]; inchangees: number; siteSeulement: string[]; dossiersSiteSeulement: string[];
};

const ARCHIVE = "_oldLeekScript";
const RELEASE_FILE = "DEPLOYED.ts";

/** Ordre de `compareCodePoints` (scripts/deploy/sources.mjs) : octets UTF-8. */
export const compareCodePoints = (a: string, b: string) => Buffer.compare(Buffer.from(a, "utf8"), Buffer.from(b, "utf8"));
const depth = (path: string) => path.split("/").length - 1;

/** Chemin d'IA validé : ni vide, ni `.`, ni `..`, `\` ramené à `/` (`normalizeAiPath`). */
export function normalizeAiPath(path: unknown): string {
  const normalized = String(path).replace(/\\/g, "/").replace(/^\/+|\/+$/g, "");
  const parts = normalized.split("/");
  if (!normalized || parts.some((p) => p === "" || p === "." || p === "..")) throw new Error(`Chemin d'IA invalide : ${String(path).slice(0, 200)}`);
  return parts.join("/");
}

/** Fichier de version à la racine (`DEPLOYED.ts`, toute casse, avec ou sans extension) : hors comparaison. */
export function isReleaseFile(path: string): boolean {
  const name = path.replace(/\\/g, "/").replace(/^\/+|\/+$/g, "").toLowerCase();
  return name === RELEASE_FILE.toLowerCase() || name === RELEASE_FILE.replace(/\.[^.]*$/, "").toLowerCase();
}

/**
 * IA et dossiers du dépôt à déployer, d'après l'arbre Git du commit : `src/**\/*.ts` (extension sans casse, ramenée à
 * `.ts`), hors `src/_oldLeekScript/` et `DEPLOYED.ts` ; tous les dossiers de `src/`. Un chemin avec `..` ou un lien
 * symbolique fait échouer l'aperçu. Dossiers triés par profondeur puis chemin, fichiers par chemin.
 */
export function localSources(entries: TreeEntry[]): Local {
  const folders: string[] = [];
  const files: LocalFile[] = [];
  for (const e of entries) {
    if (typeof e?.path !== "string" || !e.path.startsWith("src/")) continue;
    const rel = e.path.slice(4);
    if (rel === ARCHIVE || rel.startsWith(`${ARCHIVE}/`)) continue;
    if (e.type === "tree") {
      folders.push(normalizeAiPath(rel));
    } else if (e.type === "blob" && /\.ts$/i.test(rel)) {
      if (e.mode === "120000") throw new Error(`Lien symbolique non pris en charge : ${e.path.slice(0, 200)}`);
      const path = normalizeAiPath(rel.replace(/\.ts$/i, ".ts"));
      if (isReleaseFile(path)) continue;
      files.push({ path, src: e.path, blob: String(e.sha ?? ""), size: Number(e.size) });
    }
  }
  if (new Set(files.map((f) => f.path)).size !== files.length) throw new Error("Deux fichiers du dépôt donnent le même chemin d'IA.");
  folders.sort((a, b) => depth(a) - depth(b) || compareCodePoints(a, b));
  files.sort((a, b) => compareCodePoints(a.path, b.path));
  return { folders, files };
}

/** Plafonds de lecture du dépôt : nombre d'IA, taille d'une IA, taille totale (octets, d'après l'arbre Git). */
export const LIMITS = { files: 2000, blob: 1_000_000, total: 20_000_000 };

/** Refuse un dépôt trop gros avant toute lecture de blob : message clair, aucune lecture partielle. */
export function checkSizes(files: LocalFile[], limits = LIMITS): void {
  if (files.length > limits.files) throw new Error(`Trop d'IA dans src/ : ${files.length}, ${limits.files} au plus.`);
  let total = 0;
  for (const f of files) {
    if (!Number.isFinite(f.size) || f.size < 0) throw new Error(`Taille inconnue dans l'arbre Git : ${f.src}`);
    if (f.size > limits.blob) throw new Error(`IA trop grande : ${f.src} (${f.size} octets, ${limits.blob} au plus).`);
    total += f.size;
  }
  if (total > limits.total) throw new Error(`Code des IA trop gros : ${total} octets, ${limits.total} au plus.`);
}

/** Arborescence rendue par `ai/get-farmer-tree` : dossiers (chemins) et IA (`{ path }`). Forme inattendue : erreur. */
export function remoteTree(raw: any): Remote {
  if (raw === null || typeof raw !== "object" || !Array.isArray(raw.folders) || !Array.isArray(raw.files)) {
    throw new Error(`Arborescence des IA illisible (${raw?.error ?? "réponse inattendue"}).`);
  }
  const pathOf = (x: any) => normalizeAiPath(typeof x === "string" ? x : x?.path);
  return { folders: raw.folders.map(pathOf), files: raw.files.map(pathOf) };
}

/** IA du dépôt déjà présentes sur le site : leur code est à lire pour savoir si elles changent. */
export function toRead(local: Local, remote: Remote): string[] {
  const existing = new Set(remote.files);
  return local.files.map((f) => f.path).filter((p) => existing.has(p));
}

/**
 * Actions d'un déploiement (`planDeployment`) : dossiers à créer, IA à créer, IA dont le code diffère, IA identiques,
 * IA et dossiers présents seulement sur le site (les plus profonds d'abord). `code` : code du dépôt par chemin d'IA,
 * fins de ligne en LF ; `remoteCode` : code du site par chemin, pour chaque chemin de `toRead`.
 */
export function planOf(local: Local, code: Record<string, string>, remote: Remote, remoteCode: Record<string, string>): Plan {
  const existingFiles = new Set(remote.files);
  const existingFolders = new Set(remote.folders);
  const localFiles = new Set(local.files.map((f) => f.path));
  const localFolders = new Set(local.folders);
  const plan: Plan = { creerDossiers: local.folders.filter((p) => !existingFolders.has(p)), creer: [], maj: [], inchangees: 0, siteSeulement: [], dossiersSiteSeulement: [] };
  for (const f of local.files) {
    if (!existingFiles.has(f.path)) {
      plan.creer.push(f.path);
      continue;
    }
    if (typeof code[f.path] !== "string") throw new Error(`Code du dépôt absent : ${f.path}`);
    if (typeof remoteCode[f.path] !== "string") throw new Error(`Code du site absent : ${f.path}`);
    if (remoteCode[f.path] === code[f.path]) plan.inchangees++;
    else plan.maj.push(f.path);
  }
  plan.siteSeulement = [...existingFiles].filter((p) => !localFiles.has(p) && !isReleaseFile(p)).sort(compareCodePoints);
  plan.dossiersSiteSeulement = [...existingFolders].filter((p) => !localFolders.has(p)).sort((a, b) => depth(b) - depth(a) || compareCodePoints(b, a));
  return plan;
}

// Octets que Python refuse en Windows-1252 : l'aperçu échoue plutôt que de comparer un caractère de contrôle.
const CP1252_UNDEFINED = new Set([0x81, 0x8d, 0x8f, 0x90, 0x9d]);

/** Code d'un fichier comme le lit `scripts/deploy/` : UTF-8 (BOM gardé), sinon Windows-1252 ; fins de ligne en LF. */
export function decodeSource(bytes: Uint8Array, path: string): string {
  let text: string;
  if (isUtf8(bytes)) {
    text = new TextDecoder("utf-8", { ignoreBOM: true }).decode(bytes);
  } else {
    const bad = bytes.findIndex((b) => CP1252_UNDEFINED.has(b));
    if (bad >= 0) throw new Error(`${path} : ni UTF-8 ni Windows-1252 (octet 0x${bytes[bad].toString(16)} en ${bad})`);
    text = new TextDecoder("windows-1252").decode(bytes);
  }
  return text.replace(/\r\n/g, "\n").replace(/\r/g, "\n");
}

export type Checks = { etat: "vert" | "rouge" | "en_cours" | "aucun" | "illisible"; total: number; echecs: string[]; enCours: string[]; message?: string };

const FAILED = new Set(["failure", "timed_out", "cancelled", "action_required", "startup_failure", "stale"]);

/** État des checks d'un commit : check-runs (`check_runs`) et statuts (`statuses` du statut combiné). Un échec l'emporte. */
export function checksState(runs: any[], statuses: any[]): Checks {
  const echecs: string[] = [];
  const enCours: string[] = [];
  for (const r of runs) {
    const name = String(r?.name ?? "?");
    if (r?.status !== "completed") enCours.push(name);
    else if (FAILED.has(r?.conclusion)) echecs.push(name);
  }
  for (const s of statuses) {
    const name = String(s?.context ?? "?");
    if (s?.state === "pending") enCours.push(name);
    else if (s?.state === "failure" || s?.state === "error") echecs.push(name);
  }
  const total = runs.length + statuses.length;
  const etat = echecs.length ? "rouge" : enCours.length ? "en_cours" : total ? "vert" : "aucun";
  return { etat, total, echecs, enCours };
}

// ---------------------------------------------------------------------------------------------------------------------
// Lecture GitHub et Leek Wars

const SHA_RE = /^[0-9a-f]{7,40}$/i;
/** Arrêt avant le délai de la Function (300 s) : les comptes restants sont signalés, pas abandonnés sans le dire. */
const BUDGET_MS = 270_000;
const BLOB_PARALLEL = 8;

async function readChecks(r: Repo, sha: string): Promise<Checks> {
  try {
    const runs = await gh(r, `/commits/${sha}/check-runs?per_page=100`);
    const status = await gh(r, `/commits/${sha}/status?per_page=100`);
    return checksState(runs.check_runs ?? [], status.statuses ?? []);
  } catch (e: any) {
    console.error(`Aperçu du déploiement : checks de ${sha.slice(0, 7)} illisibles`, e?.message ?? e);
    if (!(e instanceof HttpsError) || e.code !== "permission-denied") throw e;
    return {
      etat: "illisible", total: 0, echecs: [], enCours: [],
      message: "Le jeton GitHub ne lit pas les checks : ajoute les permissions Checks et Commit statuses en lecture (voir l'aide).",
    };
  }
}

/** Code de chaque IA du dépôt, par chemin d'IA : un blob lu une fois, `BLOB_PARALLEL` requêtes à la fois. */
async function readBlobs(r: Repo, files: LocalFile[], deadline: number): Promise<Record<string, string>> {
  const shas = [...new Set(files.map((f) => f.blob))];
  const bySha = new Map<string, string>();
  for (let i = 0; i < shas.length; i += BLOB_PARALLEL) {
    if (Date.now() > deadline) throw new HttpsError("deadline-exceeded", "Temps écoulé pendant la lecture du dépôt : relance l'aperçu.");
    await Promise.all(shas.slice(i, i + BLOB_PARALLEL).map(async (sha) => {
      if (!/^[0-9a-f]{40}$/.test(sha)) throw new HttpsError("internal", "Arbre Git inattendu : blob sans identifiant.");
      const b = await gh(r, `/git/blobs/${sha}`);
      if (b?.encoding !== "base64" || typeof b?.content !== "string") throw new HttpsError("unavailable", `Blob ${sha.slice(0, 7)} illisible.`);
      bySha.set(sha, b.content);
    }));
  }
  const code: Record<string, string> = {};
  for (const f of files) code[f.path] = decodeSource(Buffer.from(bySha.get(f.blob) ?? "", "base64"), f.src);
  return code;
}

/** Plan d'un compte : arborescence du site, puis code de chaque IA déjà présente (`ai/read`, débit de `lwSend`). */
async function previewAccount(farmerId: number, local: Local, code: Record<string, string>, deadline: number): Promise<Plan> {
  const remote = remoteTree(await lwAuth(farmerId, "GET", "ai/get-farmer-tree"));
  const remoteCode: Record<string, string> = {};
  for (const path of toRead(local, remote)) {
    if (Date.now() > deadline) throw new Error("Temps écoulé : aperçu de ce compte incomplet, relance-le plus tard.");
    const ai = await lwAuth(farmerId, "POST", "ai/read", { path });
    if (typeof ai?.code !== "string") throw new Error(`IA ${path} illisible (${ai?.error ?? "réponse inattendue"}).`);
    remoteCode[path] = ai.code;
  }
  return planOf(local, code, remote, remoteCode);
}

/**
 * Aperçu à blanc du déploiement d'un commit (par défaut, la tête de la branche par défaut) sur chaque compte de
 * l'appelant. Refuse un commit absent de la branche par défaut ; rend l'état de ses checks. 10 aperçus par jour.
 */
export const previewDeploy = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], timeoutSeconds: 300 }, async (req) => {
  const started = Date.now();
  const uid = await requireMember(req);
  const asked = req.data?.commit == null || req.data?.commit === "" ? null : String(req.data.commit).trim();
  if (asked !== null && !SHA_RE.test(asked)) throw new HttpsError("invalid-argument", "Commit attendu : 7 à 40 caractères hexadécimaux.");
  await quota(uid, "previewdeploy", 10, "Plafond de 10 aperçus du déploiement par jour atteint.");
  const r = await requireRepo(uid, req.auth?.token.admin === true);

  const branch = String((await gh(r, "")).default_branch);
  const commit = await gh(r, `/commits/${enc(asked ?? branch)}`);
  const sha = String(commit.sha);
  const sha7 = sha.slice(0, 7);
  const lastSrc = await gh<any[]>(r, `/commits?sha=${sha}&path=src&per_page=1`);
  const titre = lastSrc[0]?.commit?.message ? strategy(String(lastSrc[0].commit.message)) : null;
  const sujet = String(commit.commit?.message ?? "").split("\n")[0];
  const checks = await readChecks(r, sha);
  const base = { repo: r.name, branche: branch, commit: sha, sha7, titre, sujet, checks };

  // Le commit doit être la tête de la branche par défaut ou un de ses ancêtres.
  if (asked !== null) {
    const cmp = await gh(r, `/compare/${enc(branch)}...${sha}?per_page=1`);
    if (cmp.status !== "identical" && cmp.status !== "behind") {
      return { ...base, refus: `Le commit ${sha7} n'est pas sur la branche ${branch} : HQ ne le déploierait pas.`, deployable: false, comptes: [] };
    }
  }

  const tree = await gh(r, `/git/trees/${String(commit.commit?.tree?.sha)}?recursive=1`);
  if (tree.truncated) throw new HttpsError("failed-precondition", "Arbre du dépôt trop grand pour une seule lecture GitHub.");
  let local: Local;
  try {
    local = localSources(tree.tree ?? []);
    checkSizes(local.files);
  } catch (e: any) {
    console.error(`Aperçu du déploiement : sources de ${sha7} refusées`, e?.message ?? e);
    throw new HttpsError("failed-precondition", String(e?.message ?? e));
  }
  if (!local.files.length) throw new HttpsError("failed-precondition", `Aucune IA (src/**/*.ts) dans le commit ${sha7}.`);

  const db = getFirestore();
  const accounts = (await db.collection("accounts").where("ownerUid", "==", uid).get()).docs
    .sort((a, b) => Number(a.get("farmerId")) - Number(b.get("farmerId")));
  let code: Record<string, string>;
  try {
    code = accounts.length ? await readBlobs(r, local.files, started + BUDGET_MS) : {};
  } catch (e: any) {
    console.error(`Aperçu du déploiement : code de ${sha7} illisible`, e?.message ?? e);
    throw e instanceof HttpsError ? e : new HttpsError("failed-precondition", String(e?.message ?? e));
  }

  const deadline = started + BUDGET_MS;
  const comptes = [];
  for (const doc of accounts) {
    // Identifiant pris dans l'id du document (celui des identifiants chiffrés) ; vérification explicite avant toute
    // session Leek Wars : seuls les comptes de l'appelant, cohérents, sont lus.
    const farmerId = Number(doc.id);
    const nom = String(doc.get("name") ?? farmerId);
    if (doc.get("ownerUid") !== uid || !Number.isInteger(farmerId) || doc.get("farmerId") !== farmerId) {
      console.error(`Aperçu du déploiement : compte ${doc.id} écarté (propriétaire ou identifiant incohérent)`);
      continue;
    }
    if (Date.now() > deadline) {
      comptes.push({ farmerId, nom, erreur: "Temps écoulé avant ce compte : relance l'aperçu." });
      continue;
    }
    try {
      comptes.push({ farmerId, nom, ...(await previewAccount(farmerId, local, code, deadline)) });
    } catch (e: any) {
      console.error(`Aperçu du déploiement : compte ${nom} (${farmerId}) en échec`, e?.message ?? e);
      comptes.push({ farmerId, nom, erreur: toHttps(e).message });
    }
  }
  return { ...base, refus: null, deployable: checks.etat === "vert", comptes };
});
