/**
 * Déploiement des IA par HQ (ADR-003), étape 2 : fonctions pures du déploiement réel, testées par `test/deployRelease.test.js`.
 * - `DEPLOYED.ts` au format de `scripts/deploy/release.mjs` (`buildContent`, `describeVersion`) du dépôt d'IA : `LOG_VERSION`
 *   (`archive.ts`) lit la ligne « Version : » que l'IA écrit d'après `DEPLOYED_VERSION`.
 * - Empreinte des sources (`hashSources` de `publications.mjs`) et numéro de version par éleveur.
 * - Ordre des écritures d'un compte et état d'un compte ou d'un déploiement.
 * Cas de référence (sorties de release.mjs et publications.mjs) : `test/fixtures/deploy-release.json`.
 */
import { createHash } from "node:crypto";
import { compareCodePoints, type Plan } from "./hqDeploy";

// ---------------------------------------------------------------------------------------------------------------------
// DEPLOYED.ts

/** Commit décrit par `DEPLOYED.ts` : le dernier qui touche `src/` (`readGitState`). */
export type ReleaseState = { commit: string | null; subject: string; message: string };

const STRATEGY_LINE = /^Strat[eé]gie[ \t]*:[ \t]*(.+)$/im;
const VERSION_LINE = /^Version[ \t]*:[ \t]*(.+)$/im;
const squash = (text: string) => text.split(/\s+/).filter(Boolean).join(" ");

/** `3 (5b353d5) — <ligne Version:>` (sinon le sujet) ; le commit seul sans numéro ; null sans commit. */
export function describeVersion(state: ReleaseState, number: number | null = null): string | null {
  const commit = state.commit;
  if (!commit) return null;
  const written = VERSION_LINE.exec(state.message || "");
  const text = written ? written[1].trim() : state.subject ?? "";
  const label = Number.isInteger(number) ? `${number} (${commit.slice(0, 7)})` : commit.slice(0, 7);
  return `${label} — ${text}`.replace(/^[ —]+|[ —]+$/g, "");
}

function utcStamp(epochSeconds: number): string {
  const date = new Date(epochSeconds * 1000);
  const pad = (value: number) => String(value).padStart(2, "0");
  return `${date.getUTCFullYear()}-${pad(date.getUTCMonth() + 1)}-${pad(date.getUTCDate())} ${pad(date.getUTCHours())}:${pad(date.getUTCMinutes())} UTC`;
}

/**
 * Contenu de `DEPLOYED.ts` (`buildContent` de release.mjs, sans tag ni sources modifiées : HQ déploie un commit) : des
 * commentaires et la constante `DEPLOYED_VERSION`, rien d'exécutable d'autre. `now` en secondes.
 */
export function buildRelease(state: ReleaseState, branch: string, { now, number }: { now: number; number: number | null }): string {
  const strategy = STRATEGY_LINE.exec(state.message || "");
  const lines = [
    "Généré par LWGarden à chaque PUSH : ne pas modifier. Seule la constante DEPLOYED_VERSION est lue par l'IA.",
    "",
    `Version : ${describeVersion(state, number) || "inconnue (git indisponible)"}`,
    `Déployée le : ${utcStamp(now)} depuis ${branch || "branche inconnue"}`,
    `Stratégie : ${strategy ? strategy[1].trim() : "non renseignée"}`,
  ];
  const body = lines.map((line) => `// ${squash(line)}`.trimEnd()).join("\n");
  const version = describeVersion(state, number) || "inconnue";
  return `// @version:5.8\n${body}\nexport const DEPLOYED_VERSION = ${JSON.stringify(squash(version))}\n`;
}

/** Ligne `export const DEPLOYED_VERSION = …` d'un fichier de version, ou null : deux fichiers de même ligne décrivent la même version. */
export function releaseLine(content: unknown): string | null {
  return typeof content === "string" ? /^export const DEPLOYED_VERSION = .*$/m.exec(content)?.[0] ?? null : null;
}

/** Version annoncée par `DEPLOYED.ts` sur le site : numéro (null si absent), commit court, texte. */
export type Announced = { numero: number | null; commit: string; texte: string };

/**
 * Lit `DEPLOYED_VERSION = "N (sha7) — texte"` (ou `"sha7 — texte"`, sans numéro) dans le code de `DEPLOYED.ts`, écrit par
 * HQ ou par `release.mjs`. Null si la constante manque ou ne suit pas ce format (« inconnue », chaîne mal formée).
 */
export function parseDeployedVersion(code: unknown): Announced | null {
  const line = releaseLine(code);
  const literal = line ? /^export const DEPLOYED_VERSION = (".*")\s*;?\s*$/.exec(line)?.[1] : undefined;
  if (!literal) return null;
  let value: unknown;
  try {
    value = JSON.parse(literal);
  } catch {
    return null;
  }
  const m = typeof value === "string" ? /^(?:(\d{1,9}) \()?([0-9a-f]{7,40})\)?(?: — (.*))?$/.exec(value) : null;
  if (!m) return null;
  return { numero: m[1] ? Number(m[1]) : null, commit: m[2].slice(0, 7), texte: (m[3] ?? "").trim().slice(0, 300) };
}

/** Conformité d'un compte : `DEPLOYED.ts` annonce-t-il la version que HQ croit en ligne (même commit court, même numéro) ? */
export function conformity(
  annonce: Announced | null, attendu: { numero: number | null; commit: string } | null,
): "conforme" | "ecart" | "illisible" {
  if (!annonce) return "illisible";
  if (!attendu) return "ecart";
  return attendu.commit.slice(0, 7) === annonce.commit && attendu.numero === annonce.numero ? "conforme" : "ecart";
}

// ---------------------------------------------------------------------------------------------------------------------
// Empreinte et numéro de version

const sha512 = (text: string) => createHash("sha512").update(text, "utf8").digest("hex");

/** Empreinte des sources déployées (`hashSources` de publications.mjs) : paires (chemin d'IA, SHA-512 du code). */
export function hashSources(code: Record<string, string>): string {
  const pairs = Object.entries(code).map(([path, text]) => [path, sha512(text)] as const)
    .sort(([pathA, hashA], [pathB, hashB]) => compareCodePoints(pathA, pathB) || compareCodePoints(hashA, hashB));
  const digest = createHash("sha256");
  for (const [path, hash] of pairs) digest.update(`${path}:${hash}\n`, "utf8");
  return digest.digest("hex");
}

/**
 * Compteur de versions d'un éleveur (`deployCounters/{uid}`) : plus grand numéro donné, empreinte et commit de `src/` de la
 * dernière version numérotée, numéro de chaque commit de `src/` déjà publié.
 */
export type Counter = { last: number; lastHash: string | null; lastCommit: string | null; numbers: Record<string, number> };

const SHA40 = /^[0-9a-f]{40}$/;
/** Saut de numéro accepté au plus depuis `publications.json`, au-delà du dernier numéro connu de HQ. */
export const MAX_JUMP = 1000;

/**
 * Numéro de la version `srcCommit` (dernier commit de `src/`) d'empreinte `hash`. Un commit déjà numéroté garde son numéro
 * (même règle que `nextVersionNumber`, numéro commun à tous les comptes) ; des sources identiques à la dernière version
 * gardent son numéro ; sinon un de plus que le plus grand (1 pour un nouvel éleveur).
 */
export function nextNumber(counter: Counter | null, srcCommit: string, hash: string): { number: number; counter: Counter } {
  const c: Counter = counter ?? { last: 0, lastHash: null, lastCommit: null, numbers: {} };
  const known = c.numbers[srcCommit];
  if (Number.isInteger(known)) {
    // Retour à une version plus ancienne : l'empreinte de la dernière version reste celle de la dernière, sinon un nouveau
    // commit aux sources identiques à la dernière version prendrait un nouveau numéro (et l'ancien code le dernier).
    const latest = known >= c.last;
    return {
      number: known,
      counter: { last: Math.max(c.last, known), lastHash: latest ? hash : c.lastHash, lastCommit: latest ? srcCommit : c.lastCommit, numbers: { ...c.numbers } },
    };
  }
  const number = c.lastHash !== null && c.lastHash === hash && c.last > 0 ? c.last
    : Math.max(c.last, 0, ...Object.values(c.numbers)) + 1;
  return {
    number,
    counter: { last: Math.max(c.last, number), lastHash: hash, lastCommit: srcCommit, numbers: { ...c.numbers, [srcCommit]: number } },
  };
}

/**
 * Un seul numéroteur (ADR-003) : fusionne les numéros de `publications.json` (workflow du dépôt d'IA) dans le compteur de HQ,
 * avant chaque déploiement. Un commit numéroté par le workflow garde son numéro ; un commit numéroté des deux côtés garde
 * celui de HQ (déjà écrit dans `DEPLOYED.ts` et le journal) ; le plus grand numéro est celui des deux. Si le workflow a
 * publié plus loin que HQ, l'empreinte de la dernière version de HQ n'est plus celle de la dernière version : oubliée.
 * Le fichier n'est pas fiable : un numéro au-delà du dernier numéro connu + `MAX_JUMP` est ignoré (il serait gardé pour
 * toujours), comme un numéro non entier ou négatif (`counterFromPublications`).
 */
export function mergeCounter(counter: Counter | null, publications: unknown): Counter {
  const c: Counter = counter ?? { last: 0, lastHash: null, lastCommit: null, numbers: {} };
  const read = counterFromPublications(publications);
  const ceiling = (Number.isSafeInteger(c.last) ? c.last : 0) + MAX_JUMP;
  const kept = Object.fromEntries(Object.entries(read.numbers).filter(([, n]) => n <= ceiling));
  const imported: Counter = {
    last: Math.max(0, ...Object.values(kept)), lastHash: null, lastCommit: read.lastCommit && read.lastCommit in kept ? read.lastCommit : null, numbers: kept,
  };
  const numbers = { ...imported.numbers, ...c.numbers };
  const last = Math.max(c.last, 0, ...Object.values(numbers));
  if (imported.last <= c.last) return { last, lastHash: c.lastHash, lastCommit: c.lastCommit, numbers };
  const lastCommit = Object.entries(imported.numbers).find(([, n]) => n === imported.last)?.[0] ?? imported.lastCommit;
  return { last, lastHash: null, lastCommit, numbers };
}

/**
 * Compteur repris de `data/publications.json` du dépôt d'IA (import unique, administrateur) : numéro de chaque commit publié,
 * plus grand numéro, commit de la publication la plus récente. L'empreinte n'y figure pas : null. Entrée illisible ignorée.
 */
export function counterFromPublications(raw: unknown): Counter {
  if (!Array.isArray(raw)) throw new Error("publications.json n'est pas une liste");
  const valid = raw.filter((p: any) => p && typeof p === "object" && typeof p.commit === "string" && SHA40.test(p.commit)
    && Number.isSafeInteger(p.number) && p.number > 0);
  const numbers: Record<string, number> = {};
  for (const p of valid) numbers[p.commit] ??= p.number;
  const latest = [...valid].sort((a, b) => (Number(a.published_at) || 0) - (Number(b.published_at) || 0)).pop();
  return { last: Math.max(0, ...Object.values(numbers)), lastHash: null, lastCommit: latest?.commit ?? null, numbers };
}

// ---------------------------------------------------------------------------------------------------------------------
// Écritures d'un compte

export type Action = { kind: "dossier" | "creer" | "maj"; path: string };

/**
 * Écritures d'un compte, dans l'ordre (ADR-003) : dossiers absents (les moins profonds d'abord, ordre de `planOf`), IA
 * absentes (création puis écriture), IA dont le code diffère. La corbeille (`deployTrash.ts`, sur demande) et
 * `DEPLOYED.ts` viennent après, à part.
 */
export function actionsOf(plan: Pick<Plan, "creerDossiers" | "creer" | "maj">): Action[] {
  return [
    ...plan.creerDossiers.map((path) => ({ kind: "dossier" as const, path })),
    ...plan.creer.map((path) => ({ kind: "creer" as const, path })),
    ...plan.maj.map((path) => ({ kind: "maj" as const, path })),
  ];
}

/** Dossier et nom d'une IA à créer (`ai/create` reçoit le chemin du dossier, vide à la racine, et le nom avec `.ts`). */
export function folderAndName(path: string): { folder: string; name: string } {
  const slash = path.lastIndexOf("/");
  return { folder: slash < 0 ? "" : path.slice(0, slash), name: path.slice(slash + 1) };
}

export type AccountState = "en attente" | "en cours" | "ok" | "partiel" | "échec";
export const FINAL_STATES: AccountState[] = ["ok", "partiel", "échec"];

/**
 * État d'un compte une fois son travail fini : `ok` si toutes les écritures et `DEPLOYED.ts` sont faits, `échec` si une
 * erreur est survenue avant toute écriture, `partiel` sinon (le site mélange deux versions : relancer le déploiement).
 * `trashIssue` : mise à la corbeille demandée mais refusée (plafond) ou en erreur, le reste écrit : `partiel`.
 */
export function accountState(done: number, error: string | null, trashIssue = false): AccountState {
  if (!error) return trashIssue ? "partiel" : "ok";
  return done > 0 ? "partiel" : "échec";
}

/** État d'un déploiement d'après ceux de ses comptes : `en cours` tant qu'un compte n'a pas fini. */
export function deploymentState(states: AccountState[]): AccountState | "en cours" {
  if (!states.length) return "échec";
  if (states.some((s) => !FINAL_STATES.includes(s))) return "en cours";
  if (states.every((s) => s === "ok")) return "ok";
  if (states.every((s) => s === "échec")) return "échec";
  return "partiel";
}

/** Vrai si le message a une ligne « Stratégie: » d'au moins 3 caractères (`messageHasStrategySection`). */
export function hasStrategySection(message: string): boolean {
  return message.split(/\r\n|\r|\n/).some((line) => {
    const at = line.indexOf(":");
    if (at < 0) return false;
    const label = line.slice(0, at).trim().toLowerCase();
    return (label === "stratégie" || label === "strategie") && line.slice(at + 1).trim().length >= 3;
  });
}
