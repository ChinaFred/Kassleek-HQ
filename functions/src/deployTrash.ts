/**
 * Déploiement des IA par HQ (ADR-003), étape 3 : mise à la corbeille des IA et dossiers présents sur le site et absents du
 * dépôt. Fonctions testées par `test/deployTrash.test.js` (cas dans `test/fixtures/deploy-trash.json`) ; les lectures
 * (Leek Wars) sont passées en paramètre.
 * Ordre repris de `deployLocalAis` (`scripts/deploy/deploy.mjs` du dépôt d'IA) : IA d'abord (ordre de `planOf`), puis
 * dossiers vidés, les plus profonds d'abord. Exclusions : `DEPLOYED.ts` (déjà hors de `siteSeulement`), l'archive
 * `_oldLeekScript/` (toute casse), toute IA affectée à un poireau du compte, toute IA qu'une IA de poireau inclut ou
 * importe (de proche en proche, IA du dépôt comprises), tout dossier qui contient encore quelque chose. Seuls les chemins
 * que l'éleveur a confirmés partent (`confirmedOnly`).
 */
import { createHash } from "node:crypto";
import type { Local, Plan, Remote } from "./hqDeploy";

/** Suppressions (IA et dossiers) d'un compte en une fois, au plus ; au-delà, HQ ne supprime rien et le dit. */
export const MAX_TRASH = 200;
/** IA du site lues pour suivre les dépendances, au plus ; au-delà, HQ ne supprime rien. */
export const MAX_DEPENDENCY_READS = 200;
/** Taille maximale (octets UTF-8) d'un code lu pour suivre les dépendances ; au-delà, HQ ne supprime rien. */
export const MAX_CODE_BYTES = 1_000_000;
const ARCHIVE = "_oldleekscript";

/** IA gardée : jouée par des poireaux du compte, ou incluse / importée par d'autres IA gardées. */
export type Kept = { path: string; poireaux: string[]; importeePar: string[] };
/**
 * Ce que la corbeille ferait sur un compte : IA et dossiers à supprimer, dans l'ordre ; IA gardées et dossiers gardés
 * parce qu'ils contiendraient encore quelque chose ; refus (plafond, affectation ou dépendance illisible) : rien n'est
 * alors supprimé.
 */
export type Trash = { ia: string[]; dossiers: string[]; gardees: Kept[]; dossiersGardes: string[]; refus: string | null };
/** IA jouées par les poireaux : chemin (minuscules) vers le chemin tel qu'écrit et les noms des poireaux. */
export type LeekAis = Map<string, { path: string; poireaux: string[] }>;

const key = (path: string) => path.toLowerCase();
const inArchive = (path: string) => key(path).split("/")[0] === ARCHIVE;
const cleanPath = (p: string) => p.replace(/\\/g, "/").replace(/^\/+|\/+$/g, "");
const refused = (refus: string): Trash => ({ ia: [], dossiers: [], gardees: [], dossiersGardes: [], refus });

/**
 * IA jouée par chaque poireau : `farmer/get/{id}` (API publique, champ `leeks[id].ai_path`, vérifié le 2026-12-06), plus
 * `leek_ais` de `ai/get-farmer-tree` s'il est présent (poireau -> chemin, lu par le site dans `filesystem.ts` ; réponse
 * authentifiée, sans le cache de l'API publique). Union des deux. `ai_path` null : poireau sans IA. Champ absent ou d'un
 * autre type : erreur, pour ne jamais supprimer une IA faute d'avoir pu lire l'affectation.
 */
export function leekAis(farmer: any, treeLeekAis: unknown = undefined): LeekAis {
  const leeks = farmer?.leeks;
  if (leeks === null || typeof leeks !== "object") throw new Error("Poireaux du compte illisibles : aucune IA n'est mise à la corbeille.");
  const used: LeekAis = new Map();
  const add = (ai: string, name: string) => {
    const path = cleanPath(ai);
    const entry = used.get(key(path)) ?? { path, poireaux: [] };
    if (!entry.poireaux.includes(name)) entry.poireaux.push(name);
    used.set(key(path), entry);
  };
  for (const l of Object.values(leeks) as any[]) {
    const name = String(l?.name ?? l?.id ?? "?");
    const ai = l?.ai_path;
    if (ai === null) continue;
    if (typeof ai !== "string" || !ai.trim()) throw new Error(`IA du poireau ${name} illisible : aucune IA n'est mise à la corbeille.`);
    add(ai, name);
  }
  if (treeLeekAis !== undefined && treeLeekAis !== null) {
    if (typeof treeLeekAis !== "object" || Array.isArray(treeLeekAis)) {
      throw new Error("Affectation des IA (leek_ais) illisible : aucune IA n'est mise à la corbeille.");
    }
    for (const [id, ai] of Object.entries(treeLeekAis as Record<string, unknown>)) {
      const name = String((leeks as any)[id]?.name ?? `poireau ${id}`);
      if (ai === null) continue;
      if (typeof ai !== "string" || !ai.trim()) throw new Error(`IA du poireau ${name} illisible (leek_ais) : aucune IA n'est mise à la corbeille.`);
      add(ai, name);
    }
  }
  return used;
}

// ---------------------------------------------------------------------------------------------------------------------
// Dépendances d'une IA

/**
 * Dépendance écrite dans le code : `include("…")` (LeekScript) ou spécificateur d'`import` / `export … from` (TypeScript).
 * `strict` : vue hors commentaires ; sinon vue seulement dans le code brut (commentaire, ou chaîne prise pour un
 * commentaire), gardée si elle désigne une IA, ignorée sinon.
 */
export type Dependency = { kind: "include" | "import"; spec: string; strict: boolean };

/**
 * Code sans commentaires `/* … *\/` ni `// …`, en un seul passage (temps linéaire). Un `//` précédé de `:`, d'un guillemet
 * ou d'une barre oblique inverse est gardé (adresse, chaîne). Les chaînes ne sont pas analysées : d'où la seconde lecture
 * du code brut dans `dependenciesOf`.
 */
function withoutComments(code: string): string {
  let out = "";
  let i = 0;
  while (i < code.length) {
    if (code[i] === "/" && code[i + 1] === "*") {
      const end = code.indexOf("*/", i + 2);
      if (end < 0) break;
      out += " ";
      i = end + 2;
    } else if (code[i] === "/" && code[i + 1] === "/" && !/[:"'\\]/.test(code[i - 1] ?? "")) {
      const end = code.indexOf("\n", i + 2);
      if (end < 0) break;
      i = end;
    } else {
      out += code[i];
      i++;
    }
  }
  return out;
}

// Motifs bornés : aucune répétition sans limite, pas de temps quadratique sur un code hostile.
const PATTERNS: [RegExp, Dependency["kind"]][] = [
  [/\binclude\s{0,20}\(\s{0,20}["']([^"'\n]{1,500})["']\s{0,20}\)/g, "include"],
  [/\b(?:import|export)\b[^;"'`]{0,1000}?\bfrom\s{0,20}["']([^"'\n]{1,500})["']/g, "import"],
  [/\bimport\s{0,20}["']([^"'\n]{1,500})["']/g, "import"],
  [/\bimport\s{0,20}\(\s{0,20}["']([^"'\n]{1,500})["']\s{0,20}\)/g, "import"],
];

function scan(text: string): { at: number; kind: Dependency["kind"]; spec: string }[] {
  const found: { at: number; kind: Dependency["kind"]; spec: string }[] = [];
  for (const [re, kind] of PATTERNS) {
    for (const m of text.matchAll(re)) found.push({ at: m.index ?? 0, kind, spec: m[1].trim() });
  }
  return found.sort((a, b) => a.at - b.at);
}

/**
 * Dépendances d'un code : `include("x")` du LeekScript, et pour TypeScript `import … from "x"`, `export … from "x"`,
 * `import "x"`, `import("x")`. Les deux syntaxes sont cherchées dans tout fichier. D'abord hors commentaires (`strict`),
 * puis dans le code brut (non `strict`) : une chaîne qui contient `//` ou `/*` ne cache ainsi aucune dépendance.
 */
export function dependenciesOf(code: string): Dependency[] {
  const strict = scan(withoutComments(code)).map((d) => ({ kind: d.kind, spec: d.spec, strict: true }));
  const seen = new Set(strict.map((d) => `${d.kind}\u0000${d.spec}`));
  const loose: Dependency[] = [];
  for (const d of scan(code)) {
    const k = `${d.kind}\u0000${d.spec}`;
    if (seen.has(k)) continue;
    seen.add(k);
    loose.push({ kind: d.kind, spec: d.spec, strict: false });
  }
  return [...strict, ...loose];
}

/** Chemin `spec` lu depuis le dossier `folder` (`..`, `.`, `/` racine, comme `FileSystem.find` du site) ; null s'il sort de la racine. */
function join(folder: string, spec: string): string | null {
  const parts = spec.startsWith("/") ? [] : folder.split("/").filter(Boolean);
  for (const seg of spec.split("/")) {
    if (seg === "" || seg === ".") continue;
    if (seg === "..") {
      if (!parts.length) return null;
      parts.pop();
    } else {
      parts.push(seg);
    }
  }
  return parts.length ? parts.join("/") : null;
}

/** Noms de fichier possibles pour un chemin : tel quel, `.js` ramené à `.ts` (convention du site), `.ts`, `.leek`, `.js` ajoutés. */
function variants(path: string): string[] {
  const bare = path.replace(/\.(js|mjs|ts|leek)$/i, "");
  return [...new Set([path, `${bare}.ts`, `${bare}.leek`, `${bare}.js`, bare])];
}

const explicitPath = (spec: string) => /^(\.{1,2}\/|\/)/.test(spec);

/**
 * IA que désigne une dépendance de l'IA `from`, parmi `files` (minuscules vers chemin réel). Relatif au dossier de `from` ;
 * un spécificateur sans `./`, `../` ni `/` est aussi cherché depuis la racine. Rend [] si rien ne correspond.
 */
export function resolveDependency(dep: Pick<Dependency, "spec">, from: string, files: Map<string, string>): string[] {
  const folder = from.includes("/") ? from.slice(0, from.lastIndexOf("/")) : "";
  const bases = explicitPath(dep.spec) ? [join(folder, dep.spec)] : [join(folder, dep.spec), join("", dep.spec)];
  const out = new Set<string>();
  for (const b of bases) {
    if (b === null) continue;
    for (const v of variants(b)) {
      const hit = files.get(key(v));
      if (hit) out.add(hit);
    }
  }
  return [...out];
}

/** Code d'une IA pour suivre ses dépendances : `fromRepo` si c'est le code du dépôt (déjà en mémoire), sinon lu sur le site. */
export type ReadCode = (path: string) => Promise<{ code: string; fromRepo: boolean }>;

/**
 * IA du site seulement (`candidates`) à garder parce qu'une IA atteinte depuis `roots` les inclut ou les importe, de proche
 * en proche (toute IA atteinte est suivie, celles du dépôt comprises ; un cycle s'arrête à l'IA déjà vue).
 * `files` : toutes les IA du site après les écritures (chemins réels). Rend chemin (minuscules) -> IA qui l'importent.
 * Erreur, donc aucune suppression : code illisible ou de plus de `MAX_CODE_BYTES`, plus de `maxReads` lectures sur le site,
 * dépendance `strict` introuvable dans une IA du site (`include`, ou import relatif). Ignorées : une dépendance introuvable
 * dans le code du dépôt (testé dans le dépôt), vue seulement dans le code brut, ou un import TypeScript sans `./`, `../`
 * ni `/` (module du jeu).
 */
export async function keptDependencies(
  roots: string[], candidates: string[], files: string[], read: ReadCode, maxReads = MAX_DEPENDENCY_READS,
): Promise<Map<string, string[]>> {
  const byKey = new Map(files.map((f) => [key(f), f] as const));
  const isCandidate = new Set(candidates.map(key));
  const importers = new Map<string, string[]>();
  const seen = new Set(roots.map(key));
  const queue = [...roots];
  let reads = 0;
  while (queue.length) {
    const from = queue.shift()!;
    let got: { code: string; fromRepo: boolean };
    try {
      got = await read(from);
    } catch (e: any) {
      throw new Error(`Code de ${from} illisible (${e?.message ?? e}) : ses dépendances sont inconnues, aucune IA n'est mise à la corbeille.`);
    }
    if (typeof got?.code !== "string") throw new Error(`Code de ${from} illisible : aucune IA n'est mise à la corbeille.`);
    if (!got.fromRepo && ++reads > maxReads) {
      throw new Error(`Plus de ${maxReads} IA du site à lire pour suivre les dépendances : aucune IA n'est mise à la corbeille.`);
    }
    if (Buffer.byteLength(got.code, "utf8") > MAX_CODE_BYTES) {
      throw new Error(`Code de ${from} trop gros (plus de ${MAX_CODE_BYTES} octets) : aucune IA n'est mise à la corbeille.`);
    }
    for (const dep of dependenciesOf(got.code)) {
      const targets = resolveDependency(dep, from, byKey);
      if (!targets.length) {
        if (got.fromRepo || !dep.strict || (dep.kind === "import" && !explicitPath(dep.spec))) continue;
        throw new Error(`Dépendance introuvable : ${from} ${dep.kind === "include" ? "inclut" : "importe"} ${JSON.stringify(dep.spec.slice(0, 200))}. Aucune IA n'est mise à la corbeille.`);
      }
      for (const t of targets) {
        if (isCandidate.has(key(t))) {
          const list = importers.get(key(t)) ?? [];
          if (!list.includes(from)) importers.set(key(t), [...list, from]);
        }
        if (!seen.has(key(t))) {
          seen.add(key(t));
          queue.push(t);
        }
      }
    }
  }
  return importers;
}

// ---------------------------------------------------------------------------------------------------------------------
// Corbeille

/**
 * Dossiers vidés parmi `candidates` : un dossier ne part que si aucun fichier de `files` ni aucun dossier gardé n'est
 * dessous. Traités des plus profonds aux moins profonds, comme `remoteOnlyFolders` ; un dossier gardé garde ses parents.
 * `folders` : dossiers qui restent quoi qu'il arrive (hors candidats). Comparaison sans casse : en cas de doute, on garde.
 */
export function emptyFolders(candidates: string[], files: string[], folders: string[]): { vides: string[]; nonVides: string[] } {
  const depth = (p: string) => p.split("/").length;
  const ordered = [...candidates].sort((a, b) => depth(b) - depth(a));
  const kept = new Set(folders.map(key));
  for (const c of candidates) kept.delete(key(c));
  const fileKeys = files.map(key);
  const vides: string[] = [];
  const nonVides: string[] = [];
  for (const c of ordered) {
    const prefix = `${key(c)}/`;
    if (fileKeys.some((f) => f.startsWith(prefix)) || [...kept].some((f) => f.startsWith(prefix))) {
      nonVides.push(c);
      kept.add(key(c));
    } else {
      vides.push(c);
    }
  }
  // Ordre de sortie : celui des candidats (déjà trié par `planOf`).
  const v = new Set(vides);
  return { vides: candidates.filter((c) => v.has(c)), nonVides: candidates.filter((c) => !v.has(c)) };
}

/** IA du site seulement, hors archive : celles que la corbeille examine. */
export function trashCandidates(plan: Pick<Plan, "siteSeulement">): string[] {
  return plan.siteSeulement.filter((p) => !inArchive(p));
}

/**
 * Corbeille d'un compte, d'après le plan (`planOf`), les arborescences, l'IA de chaque poireau (`leekAis`) et les IA
 * importées par une IA gardée (`keptDependencies`). Archive `_oldLeekScript/` jamais proposée. Plus de `max`
 * suppressions : refus, listes gardées pour l'affichage.
 */
export function trashOf(
  plan: Pick<Plan, "siteSeulement" | "dossiersSiteSeulement">, remote: Remote, local: Local, used: LeekAis,
  imported: Map<string, string[]> = new Map(), max = MAX_TRASH,
): Trash {
  const ia: string[] = [];
  const gardees: Kept[] = [];
  for (const p of trashCandidates(plan)) {
    const poireaux = used.get(key(p))?.poireaux ?? [];
    const importeePar = imported.get(key(p)) ?? [];
    if (poireaux.length || importeePar.length) gardees.push({ path: p, poireaux, importeePar });
    else ia.push(p);
  }
  const removed = new Set(ia);
  const files = [...remote.files.filter((f) => !removed.has(f)), ...local.files.map((f) => f.path)];
  const folderCandidates = plan.dossiersSiteSeulement.filter((d) => !inArchive(d));
  const { vides, nonVides } = emptyFolders(folderCandidates, files, [...remote.folders, ...local.folders]);
  const total = ia.length + vides.length;
  const refus = total > max
    ? `${total} suppressions sur ce compte (${ia.length} IA, ${vides.length} dossiers) : HQ en fait ${max} au plus en une fois et n'en fait aucune. Supprime le surplus à la main sur Leek Wars.`
    : null;
  return { ia, dossiers: vides, gardees, dossiersGardes: nonVides, refus };
}

/**
 * Corbeille complète d'un compte : IA des poireaux vérifiées (une IA de poireau absente du site et du dépôt : refus, car
 * l'affectation ne correspond à rien de connu), dépendances suivies depuis toutes les IA des poireaux (code du dépôt pris
 * dans `localCode`, sinon `readSite`), puis `trashOf`. Une lecture en échec lève : l'appelant refuse la corbeille.
 */
export async function accountTrash(i: {
  plan: Pick<Plan, "siteSeulement" | "dossiersSiteSeulement">; remote: Remote; local: Local; localCode: Record<string, string>;
  used: LeekAis; readSite: (path: string) => Promise<string>; max?: number; maxReads?: number;
}): Promise<Trash> {
  const files = [...new Set([...i.remote.files, ...i.local.files.map((f) => f.path)])];
  const byKey = new Map(files.map((f) => [key(f), f] as const));
  const localByKey = new Map(i.local.files.map((f) => [key(f.path), f.path] as const));
  const roots: string[] = [];
  for (const [k, { path, poireaux }] of i.used) {
    const real = byKey.get(k);
    if (!real) {
      return refused(`IA du poireau ${poireaux.join(", ")} introuvable sur le site et dans le dépôt (${JSON.stringify(path.slice(0, 200))}) : aucune IA n'est mise à la corbeille.`);
    }
    roots.push(real);
  }
  const read: ReadCode = async (path) => {
    const repoPath = localByKey.get(key(path));
    if (repoPath !== undefined) {
      if (typeof i.localCode[repoPath] !== "string") throw new Error("code du dépôt absent");
      return { code: i.localCode[repoPath], fromRepo: true };
    }
    return { code: await i.readSite(path), fromRepo: false };
  };
  const imported = await keptDependencies(roots, trashCandidates(i.plan), files, read, i.maxReads);
  return trashOf(i.plan, i.remote, i.local, i.used, imported, i.max);
}

// ---------------------------------------------------------------------------------------------------------------------
// Confirmation de l'éleveur

/** Empreinte d'un chemin confirmé (SHA-256 tronqué à 32 caractères hexadécimaux), rangée dans `deployments/{id}`. */
export function pathHash(path: string): string {
  return createHash("sha256").update(path, "utf8").digest("hex").slice(0, 32);
}

/**
 * Corbeille réduite à ce que l'éleveur a confirmé : une IA ou un dossier recalculés par la tâche mais absents de la
 * confirmation restent sur le site (`nonConfirmees`). Les dossiers seront revérifiés vides au moment de supprimer.
 */
export function confirmedOnly(trash: Trash, confirmed: Set<string>): { trash: Trash; nonConfirmees: string[] } {
  const ok = (p: string) => confirmed.has(pathHash(p));
  return {
    trash: { ...trash, ia: trash.ia.filter(ok), dossiers: trash.dossiers.filter(ok) },
    nonConfirmees: [...trash.ia, ...trash.dossiers].filter((p) => !ok(p)),
  };
}
