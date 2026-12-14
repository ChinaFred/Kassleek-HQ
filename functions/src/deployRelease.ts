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

/**
 * Fichiers de réglage, relatifs à `src/` (`TUNING_FILES` de `scripts/deploy/publications.mjs` du dépôt d'IA) : profils des livres,
 * répliques, IA de test, fichier de version. Une version qui ne change qu'eux garde le numéro de logique et prend un build (46.1).
 */
export const TUNING_FILES = [/^Main\/[^/]+_Book\.ts$/, /^Toolbox\/Speeches\.ts$/, /^Tests\//, /^DEPLOYED(\.[a-z]+)?$/i];

/** Vrai pour un fichier de réglage ; chemin relatif à `src/` (un préfixe `src/` est accepté). */
export const isTuningFile = (path: string): boolean => {
  const relative = String(path).replace(/\\/g, "/").replace(/^src\//, "");
  return TUNING_FILES.some((pattern) => pattern.test(relative));
};

/** `46` ou `46.1` ; null sans numéro. */
export const versionLabel = (number: number | null | undefined, build: number | null | undefined = 0): string | null =>
  Number.isInteger(number)
    ? (Number.isInteger(build) && (build as number) > 0 && (build as number) <= 100_000 ? `${number}.${build}` : String(number)) : null;

/** `3 (5b353d5) — <ligne Version:>` (sinon le sujet), `46.1 (…)` pour un build ; le commit seul sans numéro ; null sans commit. */
export function describeVersion(state: ReleaseState, number: number | null = null, build = 0): string | null {
  const commit = state.commit;
  if (!commit) return null;
  const written = VERSION_LINE.exec(state.message || "");
  const text = written ? written[1].trim() : state.subject ?? "";
  const shown = versionLabel(number, build);
  const label = shown ? `${shown} (${commit.slice(0, 7)})` : commit.slice(0, 7);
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
export function buildRelease(state: ReleaseState, branch: string, { now, number, build = 0 }: { now: number; number: number | null; build?: number }): string {
  const strategy = STRATEGY_LINE.exec(state.message || "");
  const lines = [
    "Généré par LWGarden à chaque PUSH : ne pas modifier. Seule la constante DEPLOYED_VERSION est lue par l'IA.",
    "",
    `Version : ${describeVersion(state, number, build) || "inconnue (git indisponible)"}`,
    `Déployée le : ${utcStamp(now)} depuis ${branch || "branche inconnue"}`,
    `Stratégie : ${strategy ? strategy[1].trim() : "non renseignée"}`,
  ];
  const body = lines.map((line) => `// ${squash(line)}`.trimEnd()).join("\n");
  const version = describeVersion(state, number, build) || "inconnue";
  return `// @version:5.8\n${body}\nexport const DEPLOYED_VERSION = ${JSON.stringify(squash(version))}\n`;
}

/** Ligne `export const DEPLOYED_VERSION = …` d'un fichier de version, ou null : deux fichiers de même ligne décrivent la même version. */
export function releaseLine(content: unknown): string | null {
  return typeof content === "string" ? /^export const DEPLOYED_VERSION = .*$/m.exec(content)?.[0] ?? null : null;
}

/** Version annoncée par `DEPLOYED.ts` sur le site : numéro (null si absent), build (0 sans), commit court, texte. */
export type Announced = { numero: number | null; build: number; commit: string; texte: string };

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
  const m = typeof value === "string" ? /^(?:(\d{1,9})(?:\.(\d{1,6}))? \()?([0-9a-f]{7,40})\)?(?: — (.*))?$/.exec(value) : null;
  if (!m) return null;
  return {
    numero: m[1] ? Number(m[1]) : null, build: m[1] && m[2] ? Number(m[2]) : 0, commit: m[3].slice(0, 7), texte: (m[4] ?? "").trim().slice(0, 300),
  };
}

/** Conformité d'un compte : `DEPLOYED.ts` annonce-t-il la version que HQ croit en ligne (même commit court, même numéro) ? */
export function conformity(
  annonce: Announced | null, attendu: { numero: number | null; build?: number | null; commit: string } | null,
): "conforme" | "ecart" | "illisible" {
  if (!annonce) return "illisible";
  if (!attendu) return "ecart";
  return attendu.commit.slice(0, 7) === annonce.commit && attendu.numero === annonce.numero && (attendu.build ?? 0) === (annonce.build ?? 0)
    ? "conforme" : "ecart";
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
export type Counter = {
  last: number; lastHash: string | null; lastCommit: string | null; numbers: Record<string, number>;
  /** Build de chaque commit qui en a un (46.1 → 1) ; absent : aucun. */
  builds?: Record<string, number>;
};

const buildsOf = (c: Counter) => c.builds ?? {};
/** `builds` gardé seulement s'il porte un build : un compteur sans build garde sa forme d'avant. */
const withBuilds = (c: Counter, builds: Record<string, number>): Counter =>
  Object.keys(builds).length ? { ...c, builds } : c;

const SHA40 = /^[0-9a-f]{40}$/;
/** Saut de numéro accepté au plus depuis `publications.json`, au-delà du dernier numéro connu de HQ. */
export const MAX_JUMP = 1000;

/**
 * Numéro de la version `srcCommit` (dernier commit de `src/`) d'empreinte `hash`. Un commit déjà numéroté garde son numéro
 * (même règle que `nextVersionNumber`, numéro commun à tous les comptes) ; des sources identiques à la dernière version
 * gardent son numéro ; sinon un de plus que le plus grand (1 pour un nouvel éleveur).
 */
export function nextNumber(
  counter: Counter | null, srcCommit: string, hash: string, changed: string[] | null = null,
): { number: number; build: number; counter: Counter } {
  const c: Counter = counter ?? { last: 0, lastHash: null, lastCommit: null, numbers: {} };
  const builds = buildsOf(c);
  const known = c.numbers[srcCommit];
  if (Number.isInteger(known)) {
    // Retour à une version plus ancienne : l'empreinte de la dernière version reste celle de la dernière, sinon un nouveau
    // commit aux sources identiques à la dernière version prendrait un nouveau numéro (et l'ancien code le dernier).
    const latest = known >= c.last;
    return {
      number: known, build: builds[srcCommit] ?? 0,
      counter: withBuilds({ last: Math.max(c.last, known), lastHash: latest ? hash : c.lastHash, lastCommit: latest ? srcCommit : c.lastCommit, numbers: { ...c.numbers } }, { ...builds }),
    };
  }
  let number: number;
  let build = 0;
  const lastNumber = c.lastCommit ? c.numbers[c.lastCommit] : undefined;
  if (c.lastHash !== null && c.lastHash === hash && c.last > 0) {
    number = c.last;
    build = c.lastCommit ? builds[c.lastCommit] ?? 0 : 0;
  } else if (Array.isArray(changed) && changed.every(isTuningFile) && Number.isInteger(lastNumber)) {
    // Réglage seul (profils, répliques) depuis la dernière version : même logique, build suivant de ce numéro.
    number = lastNumber!;
    build = Math.max(0, ...Object.entries(c.numbers).filter(([, n]) => n === number).map(([k]) => builds[k] ?? 0)) + 1;
  } else {
    number = Math.max(c.last, 0, ...Object.values(c.numbers)) + 1;
  }
  return {
    number, build,
    counter: withBuilds(
      { last: Math.max(c.last, number), lastHash: hash, lastCommit: srcCommit, numbers: { ...c.numbers, [srcCommit]: number } },
      build > 0 ? { ...builds, [srcCommit]: build } : { ...builds },
    ),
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
  // Commit rangé après coup dans le fichier (47 → 46.1, `former_number`) : son nouveau numéro l'emporte sur celui de HQ,
  // seulement si HQ lui donnait bien l'ancien numéro (ou aucun) et que le rangement fait descendre ; son build vient du fichier.
  const formers = read.renamed ?? {};
  const renamed = Object.fromEntries(Object.entries(kept).filter(([k, n]) =>
    k in formers && n <= formers[k] && (c.numbers[k] === undefined || c.numbers[k] === formers[k])));
  const numbers = { ...imported.numbers, ...c.numbers, ...renamed };
  const keptBuilds = Object.fromEntries(Object.entries(read.builds ?? {}).filter(([k]) => k in kept));
  const builds: Record<string, number> = { ...keptBuilds, ...buildsOf(c) };
  for (const k of Object.keys(renamed)) {
    if (keptBuilds[k]) builds[k] = keptBuilds[k];
    else delete builds[k];
  }
  const last = Math.max(c.last, 0, read.last <= ceiling ? read.last : 0, ...Object.values(numbers));
  if (imported.last <= c.last) return withBuilds({ last, lastHash: c.lastHash, lastCommit: c.lastCommit, numbers }, builds);
  const lastCommit = Object.entries(imported.numbers).find(([, n]) => n === imported.last)?.[0] ?? imported.lastCommit;
  return withBuilds({ last, lastHash: null, lastCommit, numbers }, builds);
}

/**
 * Compteur repris de `data/publications.json` du dépôt d'IA (import unique, administrateur) : numéro de chaque commit publié,
 * plus grand numéro, commit de la publication la plus récente. L'empreinte n'y figure pas : null. Entrée illisible ignorée.
 */
export function counterFromPublications(raw: unknown): Counter & { renamed?: Record<string, number> } {
  if (!Array.isArray(raw)) throw new Error("publications.json n'est pas une liste");
  const valid = raw.filter((p: any) => p && typeof p === "object" && typeof p.commit === "string" && SHA40.test(p.commit)
    && Number.isSafeInteger(p.number) && p.number > 0);
  const numbers: Record<string, number> = {};
  const builds: Record<string, number> = {};
  const renamed: Record<string, number> = {};
  let former = 0;
  for (const p of valid) {
    numbers[p.commit] ??= p.number;
    if (Number.isSafeInteger(p.build) && p.build > 0 && p.build <= 100_000) builds[p.commit] ??= p.build;
    if (Number.isSafeInteger(p.former_number) && p.former_number > 0 && p.former_number !== p.number) {
      renamed[p.commit] ??= p.former_number;
      former = Math.max(former, p.former_number);
    }
  }
  const latest = [...valid].sort((a, b) => (Number(a.published_at) || 0) - (Number(b.published_at) || 0)).pop();
  // Un numéro rangé avec un autre n'est jamais redonné : il compte dans le plus grand numéro.
  const out: Counter & { renamed?: Record<string, number> } = {
    last: Math.max(0, former, ...Object.values(numbers)), lastHash: null, lastCommit: latest?.commit ?? null, numbers,
  };
  if (Object.keys(builds).length) out.builds = builds;
  if (Object.keys(renamed).length) out.renamed = renamed;
  return out;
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

/** Dossier et nom d'une IA à créer (`ai/create` reçoit le chemin du dossier, vide à la racine, et le nom avec son extension, `.ts` ou `.js`). */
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
