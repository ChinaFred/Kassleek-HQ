/**
 * Déploiement des IA par HQ (ADR-003), étape 1 : aperçu à blanc. Lit un commit du dépôt d'IA de l'appelant et, pour chacun
 * de ses comptes Leek Wars, compare `src/**\/*.ts` aux IA du site, et liste ce que la corbeille ferait (IA et dossiers
 * absents du dépôt, IA gardées parce qu'un poireau les joue). Aucune écriture, ni sur Leek Wars ni dans le dépôt.
 * Logique de comparaison reprise de `scripts/deploy/` du dépôt d'IA (`planDeployment`, `getLocalAis`), cas partagés dans
 * `functions/test/fixtures/deploy-plan.json`.
 */
import { isUtf8 } from "node:buffer";
// Compilateur chargé à la demande : seules les Functions de déploiement paient son poids en mémoire.
const tsc = (): typeof import("typescript") => require("typescript");
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore } from "firebase-admin/firestore";
import { requireMember } from "./access";
import { ACCOUNTS_KEY } from "./crypto";
import { LEEKWARS_GITHUB_TOKEN, Repo, enc, gh, quota, readPublications, requireRepo, strategy } from "./github";
import { lwAuth } from "./session";
import { toHttps } from "./fights";
import { lwGet } from "./leekwars";
import { accountTrash, leekAis, type Trash } from "./deployTrash";
import { type Counter, mergeCounter } from "./deployRelease";
import {
  type Account, type Publication, MAX_ACCOUNTS, accountsOf, buildOf, checksRefusal, importPublications, latestByAccount, ownedFarmerId, parseAccounts,
  parseVersion, publicationsOf, readFileEntries, resolveVersion, rollbackPlan, syncPublications,
} from "./deployVersions";

// ---------------------------------------------------------------------------------------------------------------------
// Fonctions pures (testées par test/hqDeploy.test.js)

/** Entrée de `git/trees?recursive=1`. */
export type TreeEntry = { path: string; type: string; mode?: string; sha?: string; size?: number };
/** IA du dépôt : chemin sur le site (racine = `src/`), chemin dans le dépôt, blob Git et sa taille en octets (arbre Git). */
export type LocalFile = { path: string; src: string; blob: string; size: number; compile?: boolean };
/**
 * Compilation voulue par le dépôt d'IA (`scripts/deploy/compilation.json`) : dossiers de premier niveau de `src/` dont les
 * `.ts` partent sur le site en JavaScript (`.js`), et `compilerOptions` de son `tsconfig.json`.
 */
export type Compilation = { dossiers: string[]; options: Record<string, unknown> };
export type Local = { folders: string[]; files: LocalFile[]; compilation?: Compilation };
export type Remote = { folders: string[]; files: string[] };
export type Plan = {
  creerDossiers: string[]; creer: string[]; maj: string[]; inchangees: number; siteSeulement: string[]; dossiersSiteSeulement: string[];
};

const ARCHIVE = "_oldLeekScript";
export const RELEASE_FILE = "DEPLOYED.ts";

/** Ordre de `compareCodePoints` (scripts/deploy/sources.mjs) : octets UTF-8. */
export const compareCodePoints = (a: string, b: string) => Buffer.compare(Buffer.from(a, "utf8"), Buffer.from(b, "utf8"));
const depth = (path: string) => path.split("/").length - 1;

/** Longueur maximale d'un segment de chemin d'IA (dossier ou nom). */
export const MAX_SEGMENT = 100;
/** Longueur maximale d'un chemin d'IA entier. */
export const MAX_PATH = 500;
const CONTROL = /[\u0000-\u001f\u007f]/;

/**
 * Chemin d'IA validé : ni vide, ni `.`, ni `..`, `\` ramené à `/` (`normalizeAiPath`). HQ refuse en plus les caractères
 * de contrôle, tout segment de plus de `MAX_SEGMENT` caractères et tout chemin de plus de `MAX_PATH` caractères. Chemin
 * cité échappé (JSON) dans l'erreur.
 */
export function normalizeAiPath(path: unknown): string {
  const normalized = String(path).replace(/\\/g, "/").replace(/^\/+|\/+$/g, "");
  const parts = normalized.split("/");
  if (!normalized || normalized.length > MAX_PATH || CONTROL.test(normalized) || parts.some((p) => p === "" || p === "." || p === ".." || p.length > MAX_SEGMENT)) {
    throw new Error(`Chemin d'IA invalide : ${JSON.stringify(String(path).slice(0, 200))}`);
  }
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
 * `compilation` : les `.ts` de ses dossiers prennent le chemin `.js` et sont marqués `compile` (comme `getLocalAis` du dépôt d'IA).
 */
export function localSources(entries: TreeEntry[], compilation?: Compilation): Local {
  const compiled = new Set(compilation?.dossiers ?? []);
  const folders: string[] = [];
  const files: LocalFile[] = [];
  for (const e of entries) {
    if (typeof e?.path !== "string" || !e.path.startsWith("src/")) continue;
    const rel = e.path.slice(4);
    // Archive exclue quelle que soit la casse (`_oldleekscript/`…).
    const top = rel.split("/")[0].toLowerCase();
    if (top === ARCHIVE.toLowerCase()) continue;
    if (e.type === "tree") {
      folders.push(normalizeAiPath(rel));
    } else if (e.type === "blob" && /\.ts$/i.test(rel)) {
      if (e.mode === "120000") throw new Error(`Lien symbolique non pris en charge : ${e.path.slice(0, 200)}`);
      const compile = compiled.has(rel.split("/")[0]) && rel.includes("/");
      const path = normalizeAiPath(rel.replace(/\.ts$/i, compile ? ".js" : ".ts"));
      if (isReleaseFile(path)) continue;
      files.push({ path, src: e.path, blob: String(e.sha ?? ""), size: Number(e.size), ...(compile ? { compile } : {}) });
    }
  }
  if (new Set(files.map((f) => f.path)).size !== files.length) throw new Error("Deux fichiers du dépôt donnent le même chemin d'IA.");
  folders.sort((a, b) => depth(a) - depth(b) || compareCodePoints(a, b));
  files.sort((a, b) => compareCodePoints(a.path, b.path));
  return compilation ? { folders, files, compilation } : { folders, files };
}

/** Chemin, dans le dépôt d'IA, de la liste des dossiers compilés ; lu aussi par son propre déploiement (`sources.mjs`). */
export const COMPILATION_FILE = "scripts/deploy/compilation.json";

/**
 * Compilation décrite par `compilation.json` (`{ "dossiers": [...] }`) et `tsconfig.json` (`compilerOptions`) du dépôt d'IA.
 * Forme inattendue : erreur (jamais de repli silencieux sur le TypeScript, qui laisserait des `.js` périmés sur le site).
 */
export function parseCompilation(listJson: string, tsconfigJson: string | null): Compilation {
  let list: any;
  try {
    list = JSON.parse(listJson);
  } catch {
    throw new Error(`${COMPILATION_FILE} illisible (JSON attendu).`);
  }
  const dossiers = list?.dossiers;
  if (!Array.isArray(dossiers) || dossiers.length > 50 || dossiers.some((d) => typeof d !== "string" || !/^[A-Za-z0-9_-]{1,100}$/.test(d))) {
    throw new Error(`${COMPILATION_FILE} : « dossiers » doit lister des noms de dossiers de src/.`);
  }
  const options: Record<string, unknown> = { target: "ES2022", module: "ESNext" };
  if (tsconfigJson !== null) {
    const read = tsc().parseConfigFileTextToJson("tsconfig.json", tsconfigJson);
    const given = read.config?.compilerOptions;
    if (read.error || given === null || typeof given !== "object" || Array.isArray(given)) throw new Error("tsconfig.json du dépôt d'IA illisible.");
    // Liste blanche : seules les options qui changent le JavaScript d'un fichier isolé, jamais celles qui gonflent la sortie.
    for (const key of COMPILER_OPTIONS) if (given[key] !== undefined) options[key] = given[key];
    const bad = tsc().convertCompilerOptionsFromJson(options, "/").errors[0];
    if (bad) throw new Error(`tsconfig.json du dépôt d'IA : ${tsc().flattenDiagnosticMessageText(bad.messageText, "\n").slice(0, 200)}`);
  }
  return { dossiers, options };
}

/** Options de `tsconfig.json` reprises du dépôt d'IA ; toute autre est ignorée. */
const COMPILER_OPTIONS = ["target", "module", "useDefineForClassFields", "experimentalDecorators", "verbatimModuleSyntax", "removeComments"];
/** Taille maximale d'un `.ts` à compiler (octets) : l'analyse d'un fichier bloque la Function, son temps doit rester borné. */
export const MAX_COMPILED_SOURCE = 200_000;

/** JavaScript d'un `.ts` du dépôt d'IA, fichier par fichier, comme `compileSource` de `scripts/deploy/sources.mjs` (même sortie). */
export function compileSource(content: string, displayPath: string, options: Record<string, unknown>): string {
  const ts = tsc();
  if (Buffer.byteLength(content) > MAX_COMPILED_SOURCE) throw new Error(`${displayPath} : fichier trop gros pour être compilé (${MAX_COMPILED_SOURCE} octets au plus).`);
  const parsed = ts.convertCompilerOptionsFromJson(options, "/");
  const out = ts.transpileModule(content, {
    compilerOptions: { ...parsed.options, noEmit: false, sourceMap: false, inlineSourceMap: false, inlineSources: false, importHelpers: false, declaration: false },
    fileName: displayPath, reportDiagnostics: true,
  });
  const error = out.diagnostics?.find((d) => d.category === ts.DiagnosticCategory.Error);
  if (error) throw new Error(`${displayPath} : ${ts.flattenDiagnosticMessageText(error.messageText, "\n").slice(0, 300)}`);
  const js = out.outputText.replace(/\r\n/g, "\n");
  // L'en-tête (`// @version`…) disparaît quand il précède un `import type` effacé : on le remet.
  const header = content.replace(/\r\n/g, "\n").match(/^(?:\/\/[^\n]*\n)+/)?.[0] ?? "";
  const full = header && !js.startsWith(header.split("\n")[0]) ? header + js : js;
  if (Buffer.byteLength(full) > LIMITS.blob) throw new Error(`${displayPath} : JavaScript compilé trop gros (${LIMITS.blob} octets au plus).`);
  return full;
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

/** Identifiant Leek Wars d'un compte de l'appelant (`deployVersions.ts`). */
export { ownedFarmerId };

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

export type Checks = {
  etat: "vert" | "rouge" | "en_cours" | "aucun" | "illisible"; total: number; echecs: string[]; enCours: string[]; message?: string;
  /** Commit dont les checks sont repris (commit sans checks qui ne change que des données, voir `dataOnly`). */
  de?: string;
};

/**
 * Vrai si les fichiers changés n'ont aucun effet sur le code ni sur les tests : `data/`, `docs/`, ou un `.md`.
 * Cas typique : le commit `publications.json` poussé par un workflow, que GitHub ne fait pas tester.
 */
export function dataOnly(files: string[]): boolean {
  return files.length > 0 && files.every((f) => /^(data|docs)\//.test(f) || (/\.md$/i.test(f) && !f.startsWith("src/")));
}

/** Nombre de commits remontés au plus pour trouver un ancêtre testé. */
const CHECKS_LOOKBACK = 10;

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

export const SHA_RE = /^[0-9a-f]{7,40}$/i;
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
      message: "Le jeton GitHub ne lit pas les checks : ajoute la permission Commit statuses en lecture ; sur un dépôt privé, un jeton à grain fin ne peut pas les lire (voir l'aide).",
    };
  }
}

/**
 * Checks du commit ; s'il n'en a aucun, ceux de son plus proche ancêtre testé, à condition que les commits entre les
 * deux ne changent que des données (`dataOnly`). Sinon « aucun ».
 */
async function checksOrTestedAncestor(r: Repo, sha: string): Promise<Checks> {
  const own = await readChecks(r, sha);
  if (own.etat !== "aucun") return own;
  const history = await gh<any[]>(r, `/commits?sha=${sha}&per_page=${CHECKS_LOOKBACK + 1}`);
  for (const c of history.slice(1)) {
    const ancestor = String(c?.sha ?? "");
    if (!/^[0-9a-f]{40}$/.test(ancestor)) break;
    const checks = await readChecks(r, ancestor);
    if (checks.etat === "aucun") continue;
    const cmp = await gh(r, `/compare/${ancestor}...${sha}`);
    const files = ((cmp.files ?? []) as any[]).map((f) => String(f?.filename ?? ""));
    if (cmp.files?.length >= 300 || !dataOnly(files)) return own;
    return { ...checks, de: ancestor.slice(0, 7) };
  }
  return own;
}

/**
 * Code de chaque IA du dépôt, par chemin d'IA : un blob lu une fois, `BLOB_PARALLEL` requêtes à la fois. `options` : options de
 * compilation (`Local.compilation.options`) ; un fichier marqué `compile` rend son JavaScript, les autres leur source.
 */
export async function readBlobs(r: Repo, files: LocalFile[], deadline: number, options?: Record<string, unknown>): Promise<Record<string, string>> {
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
  for (const f of files) {
    const text = decodeSource(Buffer.from(bySha.get(f.blob) ?? "", "base64"), f.src);
    if (f.compile && !options) throw new HttpsError("internal", `Options de compilation absentes pour ${f.src.slice(0, 200)}.`);
    if (f.compile && Date.now() > deadline) throw new HttpsError("deadline-exceeded", "Temps écoulé pendant la compilation des IA : relance.");
    code[f.path] = f.compile ? compileSource(text, f.src, options!) : text;
  }
  return code;
}

/**
 * Arborescence du site d'un compte, puis code de chaque IA déjà présente (`ai/read`, débit de `lwSend`). `treeLeekAis` :
 * champ `leek_ais` de la réponse (poireau -> chemin de son IA), tel quel ; `undefined` s'il est absent.
 */
export async function readAccount(
  farmerId: number, local: Local, deadline: number,
): Promise<{ remote: Remote; remoteCode: Record<string, string>; treeLeekAis: unknown }> {
  const raw = await lwAuth(farmerId, "GET", "ai/get-farmer-tree");
  const remote = remoteTree(raw);
  const remoteCode: Record<string, string> = {};
  for (const path of toRead(local, remote)) {
    if (Date.now() > deadline) throw new Error("Temps écoulé : lecture des IA de ce compte incomplète, relance plus tard.");
    const ai = await lwAuth(farmerId, "POST", "ai/read", { path });
    if (typeof ai?.code !== "string") throw new Error(`IA ${path} illisible (${ai?.error ?? "réponse inattendue"}).`);
    remoteCode[path] = ai.code;
  }
  return { remote, remoteCode, treeLeekAis: raw?.leek_ais };
}

/**
 * IA jouée par chaque poireau du compte, lue au moment de l'appel : `farmer/get/{id}` (API publique), champ
 * `leeks[id].ai_path`, plus `leek_ais` de `ai/get-farmer-tree` s'il est présent. Réponse illisible : erreur.
 */
export async function readLeekAis(farmerId: number, treeLeekAis: unknown) {
  const res = await lwGet<{ farmer: any }>(`farmer/get/${farmerId}`);
  if (Number(res?.farmer?.id) !== farmerId) throw new Error("Fiche du compte illisible : aucune IA n'est mise à la corbeille.");
  return leekAis(res.farmer, treeLeekAis);
}

/**
 * Corbeille d'un compte d'après son plan (`accountTrash`) : IA du site absentes du dépôt, sauf celles des poireaux et
 * ce qu'elles incluent ou importent de proche en proche (code du dépôt en mémoire, code du site lu par `ai/read`) ;
 * dossiers vidés. Lecture impossible : erreur, aucune suppression.
 */
export async function trashOfAccount(
  farmerId: number, plan: Plan, remote: Remote, local: Local, localCode: Record<string, string>, treeLeekAis: unknown,
): Promise<Trash> {
  return accountTrash({
    plan, remote, local, localCode, used: await readLeekAis(farmerId, treeLeekAis),
    readSite: async (path) => {
      const ai = await lwAuth(farmerId, "POST", "ai/read", { path });
      if (typeof ai?.code !== "string") throw new Error(ai?.error ?? "réponse inattendue");
      return ai.code;
    },
  });
}

/**
 * Plan d'un compte (ce que `readAccount` lit, comparé au code du dépôt) et ce que la corbeille ferait ; `withTrash` faux
 * (retour arrière) : corbeille non calculée (`null`), les IA plus récentes restent sur le site.
 */
async function previewAccount(farmerId: number, local: Local, code: Record<string, string>, deadline: number, withTrash: boolean) {
  const { remote, remoteCode, treeLeekAis } = await readAccount(farmerId, local, deadline);
  const plan = planOf(local, code, remote, remoteCode);
  if (!withTrash) return { ...plan, corbeille: null };
  let corbeille: Trash | { erreur: string };
  try {
    corbeille = await trashOfAccount(farmerId, plan, remote, local, code, treeLeekAis);
  } catch (e: any) {
    console.error(`Aperçu du déploiement : corbeille du compte ${farmerId} illisible`, e?.message ?? e);
    corbeille = { erreur: toHttps(e).message };
  }
  return { ...plan, corbeille };
}

/** Dernier commit touchant `src/` jusqu'à `sha` : celui que `DEPLOYED.ts` décrit (`readGitState` de publications.mjs). */
export type SrcCommit = { sha: string; subject: string; message: string; committedAt: number | null };

/**
 * Commit lu sur GitHub : branche par défaut, tête ou commit demandé, dernier commit de `src/`, checks, refus éventuel, et
 * `tete` : le commit est la tête actuelle de la branche par défaut.
 */
export type CommitInfo = {
  branche: string; commit: string; sha7: string; titre: string | null; sujet: string; src: SrcCommit | null; checks: Checks;
  refus: string | null; tree: string; tete: boolean;
};

/**
 * Lit le commit `asked` (sinon la tête de la branche par défaut), le dernier commit de `src/` et l'état des checks.
 * `refus` : le commit n'est pas la tête de la branche par défaut ni un de ses ancêtres.
 */
export async function readCommit(r: Repo, asked: string | null): Promise<CommitInfo> {
  const branch = String((await gh(r, "")).default_branch);
  const commit = await gh(r, `/commits/${enc(asked ?? branch)}`);
  const sha = String(commit.sha);
  const sha7 = sha.slice(0, 7);
  const lastSrc = await gh<any[]>(r, `/commits?sha=${sha}&path=src&per_page=1`);
  const s = lastSrc[0];
  const src: SrcCommit | null = typeof s?.sha === "string" && typeof s?.commit?.message === "string"
    ? {
      sha: s.sha, subject: String(s.commit.message).split("\n")[0].trim(), message: String(s.commit.message).trim(),
      committedAt: Number.isFinite(Date.parse(s.commit.committer?.date)) ? Math.trunc(Date.parse(s.commit.committer.date) / 1000) : null,
    }
    : null;
  const titre = src ? strategy(src.message) : null;
  const sujet = String(commit.commit?.message ?? "").split("\n")[0];
  const checks = await checksOrTestedAncestor(r, sha);
  let refus: string | null = null;
  let tete = true;
  // Le commit doit être la tête de la branche par défaut ou un de ses ancêtres.
  if (asked !== null) {
    const cmp = await gh(r, `/compare/${enc(branch)}...${sha}?per_page=1`);
    if (cmp.status !== "identical" && cmp.status !== "behind") refus = `Le commit ${sha7} n'est pas sur la branche ${branch} : HQ ne le déploierait pas.`;
    tete = cmp.status === "identical";
  }
  return { branche: branch, commit: sha, sha7, titre, sujet, src, checks, refus, tree: String(commit.commit?.tree?.sha), tete };
}

const blobText = async (r: Repo, e: TreeEntry): Promise<string> => {
  if (e.mode === "120000" || !/^[0-9a-f]{40}$/.test(String(e.sha)) || Number(e.size) > 100_000) throw new Error(`${e.path} : fichier de configuration refusé.`);
  const b = await gh(r, `/git/blobs/${e.sha}`);
  if (b?.encoding !== "base64" || typeof b?.content !== "string") throw new Error(`${e.path} illisible.`);
  return Buffer.from(b.content, "base64").toString("utf8");
};

/**
 * Compilation à appliquer à un commit : son `compilation.json` et son `tsconfig.json`. Un commit d'avant ce fichier (« Redéployer
 * la version N ») prend la liste de la branche par défaut : une fois les bibliothèques en `.js` sur le site, y renvoyer du
 * TypeScript laisserait les `.js` de la version précédente l'emporter. Dépôt sans ce fichier : rien n'est compilé.
 */
async function readCompilation(r: Repo, entries: TreeEntry[]): Promise<Compilation | undefined> {
  const find = (list: TreeEntry[], path: string) => list.find((e) => e?.type === "blob" && e.path === path);
  let list = find(entries, COMPILATION_FILE);
  if (!list) {
    const head = await gh(r, "/git/trees/HEAD?recursive=1");
    if (head.truncated) throw new Error("Arbre de la branche par défaut trop grand pour une seule lecture GitHub.");
    list = find(head.tree ?? [], COMPILATION_FILE);
    if (!list) return undefined;
  }
  const tsconfig = find(entries, "tsconfig.json");
  return parseCompilation(await blobText(r, list), tsconfig ? await blobText(r, tsconfig) : null);
}

/** IA du commit (arbre Git), plafonds de taille vérifiés ; refus lisible (`failed-precondition`) sinon. */
export async function readSources(r: Repo, info: Pick<CommitInfo, "tree" | "sha7">): Promise<Local> {
  const tree = await gh(r, `/git/trees/${enc(info.tree)}?recursive=1`);
  if (tree.truncated) throw new HttpsError("failed-precondition", "Arbre du dépôt trop grand pour une seule lecture GitHub.");
  let local: Local;
  try {
    local = localSources(tree.tree ?? [], await readCompilation(r, tree.tree ?? []));
    checkSizes(local.files);
  } catch (e: any) {
    console.error(`Déploiement : sources de ${info.sha7} refusées`, e?.message ?? e);
    throw new HttpsError("failed-precondition", String(e?.message ?? e));
  }
  if (!local.files.length) throw new HttpsError("failed-precondition", `Aucune IA (src/**/*.ts) dans le commit ${info.sha7}.`);
  return local;
}

/** Cible d'un déploiement : commit lu, comptes visés, numéro connu, version déjà publiée, retour arrière, refus éventuel. */
export type Target = {
  info: CommitInfo; comptes: Account[]; tous: Account[]; pubs: Publication[]; entries: Publication[] | null; numero: number | null; build: number;
  dejaPubliee: boolean; retour: boolean; versionRemplacee: number | null; parCompte: Record<string, number | null>;
  enLigne: Map<number, Publication>; refusControles: string | null; publicationsErreur: string | null;
};

/**
 * Cible d'un aperçu ou d'un déploiement (`commit` ou `version`, `comptes`). Relit `publications.json` (un seul numéroteur :
 * ses numéros sont fusionnés au compteur de HQ), résout une version en commit, lit le commit, et dit si c'est un retour
 * arrière (un compte visé recule vers une version déjà numérotée). `strictFile` : un `publications.json` illisible bloque
 * (déploiement) au lieu d'être signalé (aperçu) ; son import dans Firestore, lui, ne bloque jamais (signalé dans
 * `publicationsErreur`). `strict` : contrôles verts exigés même pour un retour arrière (ticket).
 */
export async function deployTarget(
  uid: string, admin: boolean, r: Repo, data: { commit: string | null; version: number | null; comptes: unknown },
  opts: { strictFile: boolean; strict: boolean },
): Promise<Target> {
  const tous = await accountsOf(uid);
  const ids = parseAccounts(data.comptes, tous.map((a) => a.farmerId), MAX_ACCOUNTS);
  const comptes = tous.filter((a) => ids.includes(a.farmerId));
  let pubs: Publication[];
  let entries: Publication[] | null;
  let publicationsErreur: string | null = null;
  if (opts.strictFile) {
    try {
      ({ entries, avertissement: publicationsErreur } = await readFileEntries(() => readPublications(r), admin, tous));
    } catch (e: any) {
      console.error("Déploiement : historique des publications illisible", e?.message ?? e);
      throw new HttpsError("failed-precondition", "Historique data/publications.json illisible : HQ ne peut pas continuer la numérotation des versions.");
    }
    // Entrées déjà nettoyées ; un échec de l'import (Firestore) n'empêche pas de déployer : publications déjà rangées.
    try {
      pubs = await importPublications(uid, entries);
    } catch (e: any) {
      console.error("Déploiement : import de publications.json impossible", e?.message ?? e);
      pubs = await publicationsOf(uid);
      publicationsErreur = "Import de data/publications.json impossible : les publications du workflow peuvent manquer.";
    }
  } else {
    ({ pubs, entries, erreur: publicationsErreur } = await syncPublications(uid, admin, tous, () => readPublications(r)));
  }
  const counterDoc = await getFirestore().doc(`deployCounters/${uid}`).get();
  const stored = counterDoc.exists ? (counterDoc.data() as Counter) : null;
  const counter = entries ? mergeCounter(stored, entries) : stored;
  let asked = data.commit;
  if (data.version !== null) {
    asked = resolveVersion(data.version, pubs, counter?.numbers);
    if (!asked) throw new HttpsError("not-found", `Version ${data.version} inconnue : aucune publication ni déploiement ne la porte.`);
  }
  const info = await readCommit(r, asked);
  const src = info.src;
  const dejaPubliee = !!src && pubs.some((p) => p.commit === src.sha);
  const numero = src ? counter?.numbers?.[src.sha] ?? null : null;
  const build = src && numero !== null ? counter?.builds?.[src.sha] ?? 0 : 0;
  const enLigne = latestByAccount(tous, pubs);
  const rb = src ? rollbackPlan({ numero, commit: src.sha }, enLigne, ids) : { retour: false, versionRemplacee: null, parCompte: {} };
  // Contrôles assouplis pour un retour arrière vers une version déjà publiée seulement (jamais pour un ticket).
  const refusControles = checksRefusal(info.checks.etat, info.checks.message, dejaPubliee && rb.retour && !opts.strict);
  return {
    info, comptes, tous, pubs, entries, numero, build, dejaPubliee, retour: rb.retour, versionRemplacee: rb.versionRemplacee, parCompte: rb.parCompte,
    enLigne, refusControles, publicationsErreur,
  };
}

/**
 * Aperçu à blanc du déploiement d'un commit (par défaut, la tête de la branche par défaut ; ou `version` : numéro déjà
 * publié) sur chaque compte visé de l'appelant (`comptes`, tous par défaut). Refuse un commit absent de la branche par
 * défaut ; rend l'état de ses checks et, pour un retour arrière, la version remplacée (sans corbeille). 10 aperçus par jour.
 */
export const previewDeploy = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], timeoutSeconds: 300 }, async (req) => {
  const started = Date.now();
  const uid = await requireMember(req);
  const asked = req.data?.commit == null || req.data?.commit === "" ? null : String(req.data.commit).trim();
  if (asked !== null && !SHA_RE.test(asked)) throw new HttpsError("invalid-argument", "Commit attendu : 7 à 40 caractères hexadécimaux.");
  const version = parseVersion(req.data?.version);
  if (asked !== null && version !== null) throw new HttpsError("invalid-argument", "Commit ou version, pas les deux.");
  await quota(uid, "previewdeploy", 10, "Plafond de 10 aperçus du déploiement par jour atteint.");
  const r = await requireRepo(uid, req.auth?.token.admin === true);

  const t = await deployTarget(uid, req.auth?.token.admin === true, r, { commit: asked, version, comptes: req.data?.comptes }, { strictFile: false, strict: false });
  const { info } = t;
  const { branche: branch, commit: sha, sha7, titre, sujet, checks } = info;
  const base = {
    repo: r.name, branche: branch, commit: sha, sha7, titre, sujet, checks,
    numero: t.numero, build: t.build, dejaPubliee: t.dejaPubliee, retour: t.retour, versionRemplacee: t.versionRemplacee,
    refusControles: t.refusControles, comptesCibles: t.comptes.map((a) => a.farmerId), publicationsErreur: t.publicationsErreur,
  };
  if (info.refus) return { ...base, refus: info.refus, deployable: false, comptes: [] };
  const local = await readSources(r, info);

  let code: Record<string, string>;
  try {
    code = t.comptes.length ? await readBlobs(r, local.files, started + BUDGET_MS, local.compilation?.options) : {};
  } catch (e: any) {
    console.error(`Aperçu du déploiement : code de ${sha7} illisible`, e?.message ?? e);
    throw e instanceof HttpsError ? e : new HttpsError("failed-precondition", String(e?.message ?? e));
  }

  const deadline = started + BUDGET_MS;
  const comptes = [];
  for (const { farmerId, name: nom } of t.comptes) {
    // Comptes vérifiés par `accountsOf` (propriétaire et identifiant cohérents) avant toute session Leek Wars.
    const online = t.enLigne.get(farmerId);
    const extra = {
      enLigne: online ? { numero: Number.isInteger(online.number) ? online.number : null, build: buildOf(online), commit: online.commit.slice(0, 7) } : null,
      versionRemplacee: t.parCompte[String(farmerId)] ?? null,
    };
    if (Date.now() > deadline) {
      comptes.push({ farmerId, nom, ...extra, erreur: "Temps écoulé avant ce compte : relance l'aperçu." });
      continue;
    }
    try {
      comptes.push({ farmerId, nom, ...extra, ...(await previewAccount(farmerId, local, code, deadline, !t.retour)) });
    } catch (e: any) {
      console.error(`Aperçu du déploiement : compte ${nom} (${farmerId}) en échec`, e?.message ?? e);
      comptes.push({ farmerId, nom, ...extra, erreur: toHttps(e).message });
    }
  }
  return { ...base, refus: null, deployable: t.refusControles === null, comptes };
});
