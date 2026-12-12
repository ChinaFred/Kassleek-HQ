import { randomInt } from "node:crypto";
import { createGunzip, gzipSync } from "node:zlib";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { onTaskDispatched } from "firebase-functions/v2/tasks";
import { applicationDefault } from "firebase-admin/app";
import { getFirestore, FieldValue, Timestamp } from "firebase-admin/firestore";
import { getFunctions } from "firebase-admin/functions";
import { getStorage } from "firebase-admin/storage";
import { requireAdmin } from "./access";
import { ACCOUNTS_KEY } from "./crypto";
import { LEEKWARS_GITHUB_TOKEN, enc, gh, requireRepo } from "./github";
import { type TreeEntry, LIMITS, checkSizes, localSources, normalizeAiPath, readBlobs } from "./hqDeploy";
import { accountsOf, latestByAccount, publicationsOf } from "./deployVersions";
import { selectFights } from "./fightSet";
import { loadRawFight } from "./rawStore";
import { cutText } from "./turnReplay";
import {
  type TConfig, type TFight, type TPlanRow, type TRow, DEFAULT_SEEDS, PARALLELISM, T_DAILY_FIGHTS, T_FIGHTS_PER_TASK, T_FIGHT_COST,
  T_MAX_BUILDS, T_MAX_FIGHTS, T_MAX_OPPONENTS, T_MAX_PROFILES, T_MAX_SEEDS, T_TEMPLATE, WEIGHTS, defaultConfig, readyConfigs, tournamentConfig,
  tournamentDeadlineMs, tournamentFights, tournamentMeasures, tournamentPlan, tournamentProgress,
} from "./tournament";

/**
 * Sonde du moteur (jalon M1 du banc de combats, ADR-005) : prouve la chaîne HQ → Cloud Run → moteur officiel → Firestore.
 * - `runEngineProbe` (administrateur) : lit le code d'IA du commit en ligne du poireau dans son dépôt (jeton chiffré existant),
 *   le build du poireau dans son dernier combat solo rangé, prépare 4 tâches × 10 combats (miroir et contre 2 IA `Test_*`),
 *   range l'entrée dans Cloud Storage, crée des adresses signées propres à la sonde (90 min) et lance une exécution du job
 *   Cloud Run `kassleek-moteur` (image `moteur/`). Plafonds écrits ici, jamais lus de l'appelant.
 * - `followEngineProbe` (Cloud Tasks, toutes les 30 s) : lit l'état de l'exécution et les résultats des tâches, les valide et
 *   les agrège dans `engineProbes/{id}`, que l'app suit (`StreamBuilder`). Une seule sonde à la fois pour tout HQ.
 * Le conteneur ne détient aucun secret et son compte de service n'a aucun rôle : il ne lit que son entrée et n'écrit que ses
 * résultats, par adresses signées. Fonctions pures testées par `test/engineProbe.test.js`.
 */

export const PROBE_FORMAT = "moteur-sonde/1";
export const RESULT_FORMAT = "moteur-sonde-resultat/1";
/**
 * Plafonds durs de la sonde (M1) : 8 tâches de 5 combats, 2 vCPU et 8 Gio par tâche, 60 min par tâche au plus. Sonde du
 * 2026-12-11 sur Cloud Run (4 tâches de 10 combats) : délai atteint, 28 combats sur 40 (médiane 158 s, max 582 s par combat),
 * d'où 5 combats par tâche.
 */
export const TASKS = 8;
export const FIGHTS_PER_TASK = 5;
export const VCPU_PER_TASK = 2;
export const TASK_TIMEOUT_S = 3600;
/** Durée de vie des adresses signées : la tâche la plus lente doit encore pouvoir écrire à la fin de son délai. */
export const URL_TTL_MS = (TASK_TIMEOUT_S + 30 * 60) * 1000;
/** Au-delà, le suivi annule l'exécution et clôt la sonde (délai d'une tâche, démarrage compris, plus une marge). */
export const FOLLOW_DEADLINE_MS = (TASK_TIMEOUT_S + 15 * 60) * 1000;
/** Sondes lancées par jour (UTC), pour tout HQ. */
export const DAILY_PROBES = 10;
export const REGION = "us-central1";
export const JOB = "kassleek-moteur";
/** IA de test du dépôt d'IA jouées contre le poireau (profils contrastés de son livre). */
export const TEST_OPPONENTS = ["Test_Offensif", "Test_Tank"];
/** Lignes de combat lues au plus dans un résultat ; seules celles dont la clé est prévue pour la tâche sont gardées. */
export const MAX_RESULT_FIGHTS = 64;
/** Taille maximale d'un résultat de tâche : imposée à l'écriture (en-tête signé) et à la lecture (téléchargement borné). */
export const MAX_RESULT_BYTES = 200_000;
/** En-tête signé dans les adresses d'écriture ; le lanceur l'envoie tel quel (`moteur/lanceur`, `Sonde.PLAGE_SORTIE`). */
export const RESULT_RANGE_HEADER = "x-goog-content-length-range";
export const RESULT_RANGE = `0,${MAX_RESULT_BYTES}`;
/**
 * Archive des combats d'une tâche (déroulé et journaux de chaque combat, écrite par le lanceur : `Sonde.PLAGE_ARCHIVE`) : une
 * ligne JSON par combat, gzip. Rangée hors de `moteur/sondes/` (règle de cycle de vie de 2 jours) : elle est gardée.
 */
export const MAX_ARCHIVE_BYTES = 20_000_000;
export const ARCHIVE_RANGE = `0,${MAX_ARCHIVE_BYTES}`;
const ARCHIVE_PREFIX = "moteur/combats";
/** Tâche d'une clé de combat (`t12-c3` → 12), null si la clé est illisible. */
export const taskOfKey = (cle: unknown): number | null => {
  const m = typeof cle === "string" ? /^t(\d{1,4})-c\d{1,3}$/.exec(cle) : null;
  return m ? Number(m[1]) : null;
};
/** Recherche des exécutions d'une sonde abandonnée : au plus 15 min après son lancement. */
export const SEARCH_MS = 15 * 60_000;
const FOLLOW_EVERY_S = 30;
const QUEUE = "followEngineProbe";
const LOCK = "usage/engineProbeLock";
const BUCKET_PREFIX = "moteur/sondes";
const TEXT = 300, SHORT = 80;

const NO_JOB =
  "Le job Cloud Run « kassleek-moteur » n'existe pas encore : le workflow « Moteur de combat » le crée quand les rôles " +
  "Google du compte de service du workflow sont accordés (voir docs/decisions/ADR-005-moteur-cloud-run.md), puis relance la sonde.";
const NO_RIGHTS =
  "Les Functions n'ont pas le droit de lancer le job Cloud Run « kassleek-moteur » : relance le workflow « Moteur de combat », " +
  "qui accorde à leur compte de service le rôle « Développeur Cloud Run » sur ce job (voir ADR-005).";
const NO_SIGN =
  "Adresses signées impossibles : accorde au compte de service des Functions le rôle « Créateur de jetons du compte de " +
  "service » sur lui-même et active Cloud Storage (voir ADR-005).";

// ---------------------------------------------------------------------------------------------------------------------
// Fonctions pures

const int = (v: unknown, min: number, max: number): number | null =>
  typeof v === "number" && Number.isSafeInteger(v) && v >= min && v <= max ? v : null;
const obj = (v: unknown): Record<string, unknown> | null => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null);

/** Entrée de `runEngineProbe` : `{leekId}`, entier positif. Tout autre champ est ignoré : taille et durée sont fixées ici. */
export function probeParams(data: unknown): { leekId: number; mode: Exclude<ProbeMode, "tournoi">; config: null } | { leekId: null; mode: "tournoi"; config: TConfig } {
  const mode = obj(data)?.mode;
  // Tournoi : aucun poireau, la configuration (builds, profils, adversaires, graines) vient de l'écran et est validée ici.
  if (mode === "tournoi") return { leekId: null, mode, config: tournamentConfig(obj(data)?.config) };
  const leekId = int(obj(data)?.leekId, 1, Number.MAX_SAFE_INTEGER);
  if (leekId === null) throw new HttpsError("invalid-argument", "Poireau attendu (leekId entier).");
  return { leekId, mode: mode === "controle" || mode === "builds" ? mode : "sonde", config: null };
}

/**
 * Mode d'une exécution du moteur : `sonde` (M1, mesure du moteur) ou `controle` (phase 0 de la campagne de sensibilité des
 * profils : profil en ligne contre son miroir et contre le robot soigneur, plus une variante « plus offensif » rejouée aux
 * mêmes graines). Mêmes plafonds, même verrou, même plafond du jour.
 */
export type ProbeMode = "sonde" | "controle" | "builds" | "tournoi";

/**
 * Mode `builds` : le poireau joue d'autres répartitions de capital et d'autres objets que les siens (le scénario du moteur
 * prend caractéristiques, armes par `item` et puces par `id`, sans contrôle de possession), avec son IA en ligne. Sert à choisir
 * avant de dépenser une potion. Recettes fixées ici, jamais lues de l'appelant :
 * - `magie` : toute la force passe en magie ; Lance-flammes et Double gun remplacent Magnum et Épée, Venin remplace Protéine ;
 * - `mixte` : le capital de la force est partagé entre force et magie ; Lance-flammes remplace l'Épée, Venin remplace Protéine.
 * Niveau 90 requis (Lance-flammes). Adversaires toujours au build en ligne.
 */
export const BUILD_MIN_LEVEL = 90;
const ITEM = { magnum: 45, sword: 277, flameThrower: 46, doubleGun: 39, protein: 8, venom: 97 };
/** Capital d'une caractéristique (force, magie…) : 2 points par capital jusqu'à 200, 1 jusqu'à 400, 1 pour 2 jusqu'à 600, puis 1 pour 3. */
export function statCapital(value: number): number {
  const v = Math.max(0, value);
  return Math.min(v, 200) / 2 + Math.max(0, Math.min(v, 400) - 200) + Math.max(0, Math.min(v, 600) - 400) * 2 + Math.max(0, v - 600) * 3;
}
/** Valeur de caractéristique qu'achète `capital` (inverse de `statCapital`, arrondie en dessous). */
export function statValue(capital: number): number {
  const c = Math.max(0, capital);
  if (c <= 100) return Math.floor(c * 2);
  if (c <= 300) return Math.floor(200 + (c - 100));
  if (c <= 700) return Math.floor(400 + (c - 300) / 2);
  return Math.floor(600 + (c - 700) / 3);
}
/** `current` sans `remove`, plus `add` (absents), au même nombre d'objets : les premiers de `current` cèdent la place. */
function swapItems(current: number[], remove: number[], add: number[]): number[] {
  const kept = current.filter((x) => !remove.includes(x) && !add.includes(x));
  const extra = Math.max(0, kept.length + add.length - current.length);
  return [...add, ...kept.slice(extra)].slice(0, Math.max(current.length, 1));
}
/** Variantes de build du mode `builds` pour le build en ligne ; erreur sous le niveau requis ou sans force à déplacer. */
export function buildVariants(build: Build): { nom: string; detail: string; build: Build }[] {
  if (build.level < BUILD_MIN_LEVEL) throw new Error(`niveau ${BUILD_MIN_LEVEL} requis pour comparer les builds (Lance-flammes)`);
  if (build.strength < 50) throw new Error("pas assez de force à déplacer vers la magie");
  const capital = statCapital(build.strength) + statCapital(Math.max(0, build.magic));
  const half = statValue(capital / 2);
  const chips = swapItems(build.chips, [ITEM.protein], [ITEM.venom]);
  return [
    {
      nom: "magie", detail: `force 0, magie ${build.strength + Math.max(0, build.magic)} ; Lance-flammes, Double gun, Venin`,
      build: { ...build, strength: 0, magic: build.strength + Math.max(0, build.magic), weapons: swapItems(build.weapons, [ITEM.magnum, ITEM.sword], [ITEM.flameThrower, ITEM.doubleGun]), chips },
    },
    {
      nom: "mixte", detail: `force ${half}, magie ${half} ; Lance-flammes, Venin`,
      build: { ...build, strength: half, magic: half, weapons: swapItems(build.weapons, [ITEM.sword], [ITEM.flameThrower]), chips },
    },
  ];
}
/** Robot soigneur du contrôle : c'est contre les soigneurs que les combats finissent en nul au tour 64. */
export const CONTROL_HEALER = "Test_Soigneur";
/** Combats du profil en ligne (témoin) dans un contrôle ; le reste (`TASKS × FIGHTS_PER_TASK` − témoins) rejoue une variante. */
export const CONTROL_BASE_FIGHTS = 32;
export const WEIGHT_LEVELS_PATH = "Classes/Plannification/WeightLevels.ts";
/** Poids d'un profil (`new LeekProfile({...})`) et la table de niveaux de `WeightLevels.ts` qui nomme leurs valeurs. */
export const PROFILE_TABLES: Record<string, string> = {
  attack: "ATTACK", kill: "KILL", defense: "DEFENSE", shield: "SHIELD", selfHeal: "SELF_HEAL", allyHeal: "ALLY_HEAL",
  allyBoost: "ALLY_BOOST", progress: "PROGRESS", survival: "SURVIVAL",
};

/** Niveaux nommés de chaque table de `WeightLevels.ts` (`export const NOM = { niveau: valeur, ... } as const`), dans l'ordre du fichier. */
export function weightLevels(source: string): Record<string, string[]> {
  const out: Record<string, string[]> = {};
  for (const m of source.matchAll(/export const ([A-Z_]{1,40}) = \{([^{}]{0,2000})\} as const/g)) {
    out[m[1]] = [...m[2].matchAll(/^\s*([A-Za-z_][A-Za-z0-9_]{0,40})\s*:/gm)].map((x) => x[1]);
  }
  return out;
}

const PROFILE_BLOCK = /new LeekProfile\(\{([^{}]{0,2000})\}\)/;
const profileLine = (key: string, table: string) => new RegExp(`(^|[\\s,{])(${key}\\s*:\\s*${table}\\.)([A-Za-z_][A-Za-z0-9_]{0,40})`);

/** Niveau de chaque poids déclaré par le premier `new LeekProfile({...})` d'un livre (`poids: TABLE.niveau`) ; null sans profil lisible. */
export function profileOf(book: string): Record<string, string> | null {
  const block = PROFILE_BLOCK.exec(book)?.[1];
  if (block === undefined) return null;
  const out: Record<string, string> = {};
  for (const [key, table] of Object.entries(PROFILE_TABLES)) {
    const m = profileLine(key, table).exec(block);
    if (m) out[key] = m[3];
  }
  return out;
}

/**
 * Source d'une variante de profil : le livre, dont le premier `new LeekProfile({...})` reçoit les niveaux de `changes`. Seul un
 * poids déjà déclaré par le livre change, et seulement vers un niveau nommé de sa table (`levels`, de `weightLevels`) : le texte
 * inséré est un identifiant connu du dépôt, jamais un texte libre. Erreur sinon.
 */
export function variantSource(book: string, changes: Record<string, string>, levels: Record<string, string[]>): string {
  const found = PROFILE_BLOCK.exec(book);
  if (!found) throw new Error("profil illisible dans le livre (new LeekProfile({...}) attendu)");
  let block = found[1];
  for (const [key, level] of Object.entries(changes)) {
    const table = PROFILE_TABLES[key];
    if (!table) throw new Error(`poids inconnu : ${cutText(key, 40)}`);
    if (!levels[table]?.includes(level)) throw new Error(`niveau inconnu pour ${key} : ${cutText(level, 40)}`);
    const line = profileLine(key, table);
    if (!line.test(block)) throw new Error(`le livre ne déclare pas le poids ${key}`);
    block = block.replace(line, (_m, before: string, head: string) => `${before}${head}${level}`);
  }
  return book.slice(0, found.index) + `new LeekProfile({${block}})` + book.slice(found.index + found[0].length);
}

/**
 * Variante « plus offensif » du contrôle : attaque et avance au niveau au-dessus de celui du livre (constat du stratège du
 * 2026-12-11 : les soigneurs reprennent nos dégâts, nuls au tour 64). Un poids déjà au plus haut reste ; erreur si rien ne change.
 */
export function offensiveVariant(book: string, levels: Record<string, string[]>): Record<string, string> {
  const now = profileOf(book);
  if (!now) throw new Error("profil illisible dans le livre (new LeekProfile({...}) attendu)");
  const changes: Record<string, string> = {};
  for (const key of ["attack", "progress"]) {
    const table = levels[PROFILE_TABLES[key]] ?? [];
    const i = table.indexOf(now[key] ?? "");
    if (i >= 0 && i + 1 < table.length) changes[key] = table[i + 1];
  }
  if (!Object.keys(changes).length) throw new Error("attaque et avance sont déjà au niveau le plus haut : pas de variante plus offensive");
  return changes;
}

/**
 * Fichiers d'IA d'un commit pour le moteur : ceux du déploiement (`localSources` : `src/**\/*.ts` hors `_oldLeekScript`),
 * plus `src/DEPLOYED.ts` qu'importe le livre, plafonds de `checkSizes`. Chemins relatifs à `src/`.
 */
export function engineFiles(entries: TreeEntry[]) {
  const { files } = localSources(entries);
  const release = entries.find((e) => e?.type === "blob" && e.path === "src/DEPLOYED.ts" && e.mode !== "120000");
  if (release) files.push({ path: normalizeAiPath("DEPLOYED.ts"), src: release.path, blob: String(release.sha ?? ""), size: Number(release.size) });
  checkSizes(files, LIMITS);
  return files;
}

/** Caractéristiques et équipement d'un poireau pour le scénario du moteur (champs de `data.leeks` de `fight/get`). */
export type Build = {
  level: number; life: number; tp: number; mp: number; strength: number; agility: number; frequency: number; wisdom: number;
  resistance: number; science: number; magic: number; cores: number; ram: number; weapons: number[]; chips: number[];
  component_templates: number[]; skin: number;
};

/** Build de `leekName` (hors invocations) dans le détail d'un combat (`fight/get`), ou null s'il n'y est pas ou est illisible. */
export function buildOf(fight: any, leekName: string): Build | null {
  const leeks = Array.isArray(fight?.data?.leeks) ? fight.data.leeks : [];
  const l = leeks.find((x: any) => x?.name === leekName && !x?.summon);
  if (!l) return null;
  const n = (k: string, min: number, max: number) => int(l[k], min, max);
  const ids = (v: unknown) => (Array.isArray(v) ? v.map((x) => int(x, 1, 1_000_000)) : null);
  const stats = {
    level: n("level", 1, 301), life: n("life", 1, 100_000), tp: n("tp", 0, 100), mp: n("mp", 0, 100), strength: n("strength", -10_000, 10_000),
    agility: n("agility", -10_000, 10_000), frequency: n("frequency", -10_000, 10_000), wisdom: n("wisdom", -10_000, 10_000),
    resistance: n("resistance", -10_000, 10_000), science: n("science", -10_000, 10_000), magic: n("magic", -10_000, 10_000),
    cores: n("cores", 0, 100), ram: n("ram", 0, 100),
  };
  const weapons = ids(l.equipment?.weapons), chips = ids(l.equipment?.chips);
  const components = Array.isArray(l.equipment?.components) ? l.equipment.components.map((c: any) => int(c?.template, 1, 1_000_000)) : [];
  if (Object.values(stats).some((v) => v === null) || !weapons || !chips || [...weapons, ...chips, ...components].some((v) => v === null)) return null;
  return {
    ...(stats as Record<keyof typeof stats, number>), weapons: weapons as number[], chips: chips as number[],
    component_templates: components as number[], skin: int(l.skin, 0, 1000) ?? 1,
  };
}

/** Combat prévu : clé, tâche, adversaire (« miroir » ou nom de l'IA de test), notre camp, jumeau (même graine rejouée) et scénario. */
export type PlannedFight = {
  cle: string; tache: number; adversaire: string; camp: 1 | 2; jumeau: string | null; scenario: Record<string, unknown>;
  /** Contrôle seulement : profil joué (`temoin` ou nom de la variante) et rang du combat témoin de même graine. */
  variante?: string; paire?: number;
};
type Ours = { id: number; name: string; farmerId: number; farmerName: string; ai: string; build: Build };

/** Scénario 1 contre 1 du moteur : notre poireau (IA `ai`, par défaut la sienne) contre `rival` au même build, à la graine donnée. */
function scenarioOf(ours: Ours, rival: { name: string; ai: string }, camp: 1 | 2, seed: number, ai = ours.ai, ourBuild = ours.build): Record<string, unknown> {
  const us = { id: ours.id, name: ours.name, type: 0, farmer: ours.farmerId, ai, ...ourBuild };
  const them = { id: 1, name: rival.name === "miroir" ? "Miroir" : rival.name, type: 0, farmer: 1, ai: rival.ai, ...ours.build };
  const [t1, t2] = camp === 1 ? [us, them] : [them, us];
  return {
    farmers: [{ id: t1.farmer, name: t1.farmer === 1 ? "Sonde" : ours.farmerName, country: "fr" }, { id: t2.farmer, name: t2.farmer === 1 ? "Sonde" : ours.farmerName, country: "fr" }],
    teams: [{ id: 1, name: t1.name }, { id: 2, name: t2.name }],
    random_seed: seed, max_turns: 64, type: 0, context: 2,
    entities: [[{ ...t1, team: 1 }], [{ ...t2, team: 2 }]],
  };
}

/**
 * Plan du contrôle (phase 0 de la campagne) : `CONTROL_BASE_FIGHTS` combats du profil en ligne (témoin), en alternance contre son
 * miroir et contre `healer`, camp de départ alterné par paire ; puis la variante (`variantAi`) rejoue contre `healer` les
 * premiers combats témoins contre lui, même graine et même camp : seul le profil diffère. Combats répartis en `TASKS` tâches.
 */
export function controlPlan(ours: Ours, healer: { name: string; ai: string }, variant: { name: string; ai: string }, seeds: number[]): PlannedFight[][] {
  const total = TASKS * FIGHTS_PER_TASK;
  if (seeds.length !== CONTROL_BASE_FIGHTS || seeds.some((s) => int(s, 1, 2 ** 31 - 1) === null)) throw new Error("graines invalides");
  const mirror = { name: "miroir", ai: ours.ai };
  const fights: Omit<PlannedFight, "cle" | "tache">[] = [];
  for (let g = 0; g < CONTROL_BASE_FIGHTS; g++) {
    const rival = g % 2 === 0 ? mirror : healer;
    const camp: 1 | 2 = (g >> 1) % 2 === 0 ? 1 : 2;
    fights.push({ adversaire: rival.name, camp, jumeau: null, variante: "temoin", paire: g, scenario: scenarioOf(ours, rival, camp, seeds[g]) });
  }
  for (let g = 1; fights.length < total; g += 2) {
    const base = fights[g];
    fights.push({ adversaire: healer.name, camp: base.camp, jumeau: null, variante: variant.name, paire: g, scenario: scenarioOf(ours, healer, base.camp, seeds[g], variant.ai) });
  }
  const plan: PlannedFight[][] = Array.from({ length: TASKS }, () => []);
  fights.forEach((f, i) => { const t = i % TASKS; plan[t].push({ cle: `t${t}-c${plan[t].length}`, tache: t, ...f }); });
  return plan;
}

/** Graines du mode `builds` : la moitié contre le soigneur (build en ligne et chaque variante), l'autre en duel contre le build en ligne. */
export const BUILD_SEEDS = 16;

/**
 * Plan du mode `builds` (2 variantes) : sur `BUILD_SEEDS / 2` graines, le build en ligne (témoin) puis chaque variante contre
 * `healer` ; sur les autres, chaque variante en duel contre le build en ligne (même IA). Même graine et même camp dans un groupe
 * (`paire`) : seul le build diffère. Combats répartis en `TASKS` tâches.
 */
export function buildsPlan(ours: Ours, healer: { name: string; ai: string }, variants: { nom: string; build: Build }[], seeds: number[]): PlannedFight[][] {
  const half = BUILD_SEEDS / 2;
  if (seeds.length !== BUILD_SEEDS || seeds.some((s) => int(s, 1, 2 ** 31 - 1) === null)) throw new Error("graines invalides");
  if (half * (1 + variants.length) + half * variants.length !== TASKS * FIGHTS_PER_TASK) throw new Error("nombre de variantes inattendu");
  const mirror = { name: "miroir", ai: ours.ai };
  const fights: Omit<PlannedFight, "cle" | "tache">[] = [];
  for (let g = 0; g < BUILD_SEEDS; g++) {
    const camp: 1 | 2 = g % 2 === 0 ? 1 : 2;
    const rival = g < half ? healer : mirror;
    if (g < half) fights.push({ adversaire: rival.name, camp, jumeau: null, variante: "temoin", paire: g, scenario: scenarioOf(ours, rival, camp, seeds[g]) });
    for (const v of variants) {
      fights.push({ adversaire: rival.name, camp, jumeau: null, variante: v.nom, paire: g, scenario: scenarioOf(ours, rival, camp, seeds[g], ours.ai, v.build) });
    }
  }
  const plan: PlannedFight[][] = Array.from({ length: TASKS }, () => []);
  fights.forEach((f, i) => { const t = i % TASKS; plan[t].push({ cle: `t${t}-c${plan[t].length}`, tache: t, ...f }); });
  return plan;
}

/**
 * Plan de la sonde : `TASKS` tâches de `FIGHTS_PER_TASK` combats. Adversaires en rotation (miroir, puis chaque IA de test),
 * camps alternés. Deux combats sont joués deux fois à la même graine dans deux tâches différentes (jumeaux A et B : le premier
 * combat des tâches 0 et 2, puis des tâches 1 et 3) pour vérifier qu'une graine rend le même combat. `seeds` : une graine par
 * combat (`TASKS × FIGHTS_PER_TASK`), tirée par l'appelant.
 */
export function probePlan(
  ours: Ours,
  opponents: { name: string; ai: string }[], seeds: number[],
): PlannedFight[][] {
  if (seeds.length !== TASKS * FIGHTS_PER_TASK || seeds.some((s) => int(s, 1, 2 ** 31 - 1) === null)) throw new Error("graines invalides");
  const rivals = [{ name: "miroir", ai: ours.ai }, ...opponents];
  const make = (g: number): Omit<PlannedFight, "cle" | "tache" | "jumeau"> => {
    const rival = rivals[g % rivals.length];
    const camp: 1 | 2 = g % 2 === 0 ? 1 : 2;
    return { adversaire: rival.name, camp, scenario: scenarioOf(ours, rival, camp, seeds[g]) };
  };
  const plan: PlannedFight[][] = [];
  for (let t = 0; t < TASKS; t++) {
    plan.push([]);
    for (let j = 0; j < FIGHTS_PER_TASK; j++) plan[t].push({ cle: `t${t}-c${j}`, tache: t, jumeau: null, ...make(t * FIGHTS_PER_TASK + j) });
  }
  // Jumeaux : le premier combat de la tâche t + 2 rejoue celui de la tâche t (même scénario, donc même graine).
  for (const [from, to, name] of [[0, 2, "A"], [1, 3, "B"]] as const) {
    if (to >= TASKS) continue;
    plan[from][0].jumeau = name;
    plan[to][0] = { ...plan[from][0], cle: `t${to}-c0`, tache: to, scenario: structuredClone(plan[from][0].scenario) };
  }
  return plan;
}

/** Entrée du conteneur (`moteur-sonde/1`), lue par `moteur/lanceur` : sources par chemin, combats et adresse de sortie par tâche. */
export function probeInput(id: string, commit: string, sources: Record<string, string>, plan: PlannedFight[][], outputs: string[], archives?: string[]) {
  if (outputs.length !== plan.length) throw new Error("une adresse de sortie par tâche");
  if (archives && archives.length !== plan.length) throw new Error("une adresse d'archive par tâche");
  return {
    format: PROBE_FORMAT, sonde: id, commit, sources,
    taches: plan.map((fights) => fights.map(({ cle, adversaire, camp, jumeau, scenario }) => ({ cle, adversaire, camp, jumeau, scenario }))),
    sorties: outputs,
    ...(archives ? { archives } : {}),
  };
}

/** Corps de `jobs.run` (API Cloud Run v2) : adresse de l'entrée, nombre de tâches et délai fixés ici. */
export function runBody(inputUrl: string, tasks = TASKS) {
  return {
    overrides: {
      containerOverrides: [{ env: [{ name: "ENTREE", value: inputUrl }] }],
      taskCount: tasks,
      timeout: `${TASK_TIMEOUT_S}s`,
    },
  };
}

/** Refus de Cloud Run traduit en message qui dit quoi faire : job absent (404), droits manquants (403, 401), autre. */
export function runRefusal(status: number, message: string): string {
  if (status === 404) return NO_JOB;
  if (status === 403 || status === 401) return NO_RIGHTS;
  return `Cloud Run refuse (${status}) : ${cutText(message, 200) ?? "erreur"}`;
}

/** État d'une exécution (API Cloud Run v2) : terminée (`completionTime`), compteurs de tâches. */
export function executionState(e: any) {
  const n = (v: unknown) => int(v, 0, 10_000) ?? 0;
  return {
    finie: typeof e?.completionTime === "string" && e.completionTime !== "",
    reussies: n(e?.succeededCount), echouees: n(e?.failedCount), annulees: n(e?.cancelledCount), enCours: n(e?.runningCount),
  };
}

/**
 * Appel `jobs.run` en erreur : « refuse » si Cloud Run a répondu 4xx (aucune exécution créée), « incertain » sinon (délai
 * dépassé, réseau : statut 0 ; erreur du serveur : 5xx) : une exécution a pu être créée.
 */
export function launchFailure(status: number): "refuse" | "incertain" {
  return status >= 400 && status < 500 ? "refuse" : "incertain";
}

/** Où en était la sonde à l'échec : rien lancé (ou refus net), lancement au résultat incertain, exécution lancée. */
export type ProbePhase = "avant" | "incertain" | "lancee";

/**
 * Suite d'un échec de `runEngineProbe`, selon la phase et l'annulation confirmée des exécutions qu'elle a pu créer :
 * - avant : place du jour rendue, verrou levé ;
 * - incertain : place gardée, verrou laissé (il expire seul) ; recherche des exécutions en file si l'annulation n'est pas confirmée ;
 * - lancée : place gardée ; verrou levé seulement si l'annulation est confirmée, recherche en file sinon.
 */
export function failurePlan(phase: ProbePhase, cancelConfirmed: boolean) {
  if (phase === "avant") return { rendrePlace: true, leverVerrou: true, chercher: false };
  return { rendrePlace: false, leverVerrou: phase === "lancee" && cancelConfirmed, chercher: !cancelConfirmed };
}

/** Nom d'exécution rendu par Cloud Run, accepté seulement sous le job attendu (`jobPath`). */
export function isOwnExecution(name: unknown, jobPath: string): name is string {
  return typeof name === "string" && name.startsWith(`${jobPath}/executions/`) && /^[A-Za-z0-9-]+$/.test(name.slice(jobPath.length + 12));
}

/**
 * Exécutions du job créées depuis `sinceMs` (marge de 60 s pour l'écart d'horloge), d'après `executions.list`. Le job ne sert
 * qu'à la sonde et le verrou n'en laisse qu'une à la fois : toute exécution récente est celle de la sonde en cours.
 */
export function recentExecutions(list: unknown, sinceMs: number, jobPath: string): { name: string; finie: boolean }[] {
  const items = Array.isArray(list) ? list : [];
  return items
    .filter((e: any) => isOwnExecution(e?.name, jobPath) && Date.parse(String(e?.createTime ?? "")) >= sinceMs - 60_000)
    .map((e: any) => ({ name: e.name as string, finie: executionState(e).finie }));
}

/** Annulation confirmée : au moins une exécution récente trouvée, et chacune annulée ou déjà finie. */
export const cancelConfirmed = (r: { recentes: number; aAnnuler: number; annulees: number }) => r.recentes > 0 && r.annulees === r.aAnnuler;

/** Mise en file Cloud Tasks refusée parce que la tâche du même nom existe déjà (relevé rejoué) : c'est un succès. */
export const taskAlreadyExists = (e: any): boolean => /task-already-exists/.test(String(e?.code ?? ""));

/**
 * Combat rendu par le lanceur. Coupures (too_much_ops) : `coupures`, budget d'opérations dépassé (comme sur le site) ;
 * `coupuresHorloge`, coupure due au temps (chien de garde du moteur : banc trop lent, ou IA qui bloque sans compter
 * d'opérations). Image antérieure au correctif de l'horloge : `coupuresHorloge` null, `coupures` mêle les deux et `erreurs`
 * compte aussi les coupures (le moteur compte chaque coupure en erreur) ; depuis, `erreurs` les exclut.
 */
export type FightResult = {
  cle: string; adversaire: string | null; camp: number | null; jumeau: string | null; graine: number | null;
  vainqueur: "nous" | "eux" | "nul" | null; tours: number | null; ms: number | null;
  ops: { nous: number | null; eux: number | null }; coupures: { nous: number; eux: number };
  coupuresHorloge: { nous: number; eux: number } | null; erreurs: { nous: number; eux: number };
  /** Tour d'IA le plus long de chaque camp (ms), null si absent. */
  tourMaxMs: { nous: number | null; eux: number | null };
  /** PV restants et PV max de chaque camp à la fin du combat (poireaux seuls) ; null : lanceur antérieur, ou combat non joué. */
  /** Mémoire résidente du lanceur après le combat (Mo) ; null : lanceur antérieur. */
  rssMo: number | null;
  pv: { nous: number; eux: number } | null; pvMax: { nous: number; eux: number } | null;
  exception: string | null; empreinte: string | null;
};
export type TaskResult = {
  tache: number; etat: "en_cours" | "fini" | "echec"; erreur: string | null; debutTacheMs: number | null; jvmPretMs: number | null;
  finMs: number | null; vcpu: number | null; memoire: { picRssMo: number | null; picConteneurMo: number | null };
  /** Garde-fou d'horloge par tour posé dans le conteneur (ms) ; null : lanceur antérieur au correctif. */
  horlogeTourMs: number | null;
  /** Combats du plan laissés par la tâche pour finir avant son délai (budget de durée du lanceur) ; null : lanceur antérieur. */
  nonJoues: number | null;
  /** Transpilation de toutes les sources avant le premier combat (lanceur) ; null : lanceur sans cette étape. */
  transpilation: { ms: number | null; fichiers: number | null; echecs: number | null }; combats: FightResult[];
};

const TIME = (v: unknown) => int(v, 1_600_000_000_000, 4_000_000_000_000);
const ETATS = new Set(["en_cours", "fini", "echec"]);
const VAINQUEURS = new Set(["nous", "eux", "nul"]);

/**
 * Résultat d'une tâche (sortie du conteneur : entrée non fiable), validé et borné : format, tâche attendue, types, textes
 * coupés ; seuls les combats dont la clé est prévue pour cette tâche sont gardés, une fois chacun. `{error}` sinon.
 */
export function checkTaskResult(raw: unknown, tache: number, expected: string[]): { result: TaskResult } | { error: string } {
  const o = obj(raw);
  if (!o) return { error: `Tâche ${tache} : résultat illisible (objet JSON attendu).` };
  if (o.format !== RESULT_FORMAT) return { error: `Tâche ${tache} : format inattendu.` };
  if (o.tache !== tache) return { error: `Tâche ${tache} : le résultat porte sur une autre tâche.` };
  const etat = typeof o.etat === "string" && ETATS.has(o.etat) ? (o.etat as TaskResult["etat"]) : null;
  if (!etat) return { error: `Tâche ${tache} : état illisible.` };
  const keys = new Set(expected);
  const seen = new Set<string>();
  const combats: FightResult[] = [];
  for (const v of Array.isArray(o.combats) ? o.combats.slice(0, MAX_RESULT_FIGHTS) : []) {
    const c = obj(v);
    const cle = typeof c?.cle === "string" ? c.cle : null;
    if (!c || !cle || !keys.has(cle) || seen.has(cle)) continue;
    seen.add(cle);
    const side = (x: unknown, max: number) => ({ nous: int(obj(x)?.nous, 0, max), eux: int(obj(x)?.eux, 0, max) });
    const coupures = side(c.coupures, 64), erreurs = side(c.erreurs, 10_000), tourMax = side(c.tourMaxMs, 24 * 3600_000);
    const horloge = obj(c.coupuresHorloge) ? side(c.coupuresHorloge, 64) : null;
    const pv = side(c.pv, 1e7), pvMax = side(c.pvMax, 1e7);
    const empreinte = typeof c.empreinte === "string" && /^[0-9a-f]{64}$/.test(c.empreinte) ? c.empreinte : null;
    combats.push({
      cle, adversaire: cutText(c.adversaire, SHORT), camp: int(c.camp, 1, 2), jumeau: cutText(c.jumeau, 4), graine: int(c.graine, 0, 2 ** 31),
      vainqueur: typeof c.vainqueur === "string" && VAINQUEURS.has(c.vainqueur) ? (c.vainqueur as FightResult["vainqueur"]) : null,
      tours: int(c.tours, 0, 200), ms: int(c.ms, 0, 24 * 3600_000), ops: side(c.ops, 1e12),
      coupures: { nous: coupures.nous ?? 0, eux: coupures.eux ?? 0 },
      coupuresHorloge: horloge && { nous: horloge.nous ?? 0, eux: horloge.eux ?? 0 },
      erreurs: { nous: erreurs.nous ?? 0, eux: erreurs.eux ?? 0 }, tourMaxMs: tourMax,
      rssMo: int(c.rssMo, 0, 1_000_000),
      pv: pv.nous !== null && pv.eux !== null ? { nous: pv.nous, eux: pv.eux } : null,
      pvMax: pvMax.nous !== null && pvMax.eux !== null ? { nous: pvMax.nous, eux: pvMax.eux } : null,
      exception: cutText(c.exception, TEXT), empreinte,
    });
  }
  const m = obj(o.memoire);
  return {
    result: {
      tache, etat, erreur: cutText(o.erreur, TEXT), debutTacheMs: TIME(o.debutTacheMs), jvmPretMs: TIME(o.jvmPretMs), finMs: TIME(o.finMs),
      vcpu: int(o.vcpu, 1, 64), memoire: { picRssMo: int(m?.picRssMo, 0, 1_000_000), picConteneurMo: int(m?.picConteneurMo, 0, 1_000_000) },
      horlogeTourMs: int(o.horlogeTourMs, 1, 24 * 3600_000), nonJoues: int(o.nonJoues, 0, FIGHTS_PER_TASK),
      transpilation: { ms: int(o.transpilationMs, 0, 24 * 3600_000), fichiers: int(o.transpilationFichiers, 0, 100_000), echecs: int(o.transpilationEchecs, 0, 100_000) },
      combats,
    },
  };
}

/** Médiane (moyenne des deux du milieu pour un nombre pair), null sur une liste vide. */
export function median(xs: number[]): number | null {
  if (!xs.length) return null;
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
}

const spread = (xs: number[]) => ({ mediane: median(xs), max: xs.length ? Math.max(...xs) : null, n: xs.length });
/** Combat rendu : vainqueur connu, sans échec du moteur. */
export const rendered = (c: FightResult) => c.vainqueur !== null && c.exception === null;

/**
 * Marge de PV d'un combat, en points de pourcentage : part de PV restants de notre camp moins celle de l'adversaire
 * (+100 : victoire sans une égratignure, −100 : l'inverse). null sans PV finaux.
 */
export function pvMargin(c: FightResult): number | null {
  if (!c.pv || !c.pvMax || c.pvMax.nous <= 0 || c.pvMax.eux <= 0) return null;
  const part = (pv: number, max: number) => Math.min(1, pv / max);
  return Math.round((part(c.pv.nous, c.pvMax.nous) - part(c.pv.eux, c.pvMax.eux)) * 1000) / 10;
}

/**
 * Mesures de la sonde à partir des résultats validés des tâches (null : pas encore de résultat) :
 * - combats rendus sur `TASKS × FIGHTS_PER_TASK`, bilan (nous) ;
 * - durée d'un combat (médiane, max) hors premier combat de chaque tâche, qui porte la mise en route à froid ;
 * - transpilation à froid par tâche : mesurée par le lanceur avant le premier combat ; à défaut, premier combat moins la
 *   médiane des suivants de la même tâche (estimation, faussée par un premier combat plus long que les autres) ; échecs ;
 * - mémoire max (pic du processus ou du conteneur), démarrage d'une tâche (lancement → script d'entrée) et de la JVM ;
 * - vCPU-secondes estimées : durée de chaque tâche (script d'entrée → fin ou dernier résultat) × `VCPU_PER_TASK` ;
 * - coupures (too_much_ops) : au budget d'opérations (`coupures`) et à l'horloge (`coupuresHorloge`, null si un résultat ne
 *   les distingue pas : `coupures` mêle alors les deux) ; tour d'IA le plus long et garde-fou d'horloge par tour ; erreurs
 *   des IA (hors coupures quand elles sont distinguées), échecs du moteur ;
 * - combats non joués (budget de durée des tâches) ; marge de PV des combats rendus qui la portent : part de PV restants à
 *   nous moins celle de l'adversaire, en points de pourcentage (médiane, min, max) ;
 * - même graine : jumeaux comparés (vainqueur, tours, empreinte des actions) ; verdict false dès qu'une paire diffère,
 *   null tant qu'une paire manque sans différence, true quand toutes les paires sont identiques.
 */
export function probeMeasures(tasks: (TaskResult | null)[], launchedAtMs: number, nowMs: number, pairs = Math.min(2, TASKS >> 1)) {
  const all = tasks.flatMap((t) => t?.combats ?? []);
  const ok = all.filter(rendered);
  const later: number[] = [], transpile: number[] = [], start: number[] = [], jvm: number[] = [], memory: number[] = [];
  let vcpuSeconds = 0;
  for (const t of tasks) {
    if (!t) continue;
    // Premier combat de la tâche dans l'ordre du plan (clé `tN-c0`), qu'il soit rendu ou non.
    const first = t.combats.find((c) => c.cle.endsWith("-c0"));
    const rest = t.combats.filter((c) => c !== first && rendered(c) && c.ms !== null).map((c) => c.ms as number);
    later.push(...rest);
    const restMedian = median(rest);
    if (t.transpilation.ms !== null) transpile.push(t.transpilation.ms);
    else if (first && rendered(first) && first.ms !== null && restMedian !== null) transpile.push(Math.max(0, first.ms - restMedian));
    if (t.debutTacheMs !== null) start.push(Math.max(0, t.debutTacheMs - launchedAtMs));
    if (t.debutTacheMs !== null && t.jvmPretMs !== null) jvm.push(Math.max(0, t.jvmPretMs - t.debutTacheMs));
    const peak = Math.max(t.memoire.picRssMo ?? 0, t.memoire.picConteneurMo ?? 0);
    if (peak > 0) memory.push(peak);
    if (t.debutTacheMs !== null) {
      const end = t.finMs ?? nowMs;
      vcpuSeconds += Math.max(0, end - t.debutTacheMs) / 1000 * VCPU_PER_TASK;
    }
  }
  const twins = new Map<string, FightResult[]>();
  for (const c of all) if (c.jumeau) twins.set(c.jumeau, [...(twins.get(c.jumeau) ?? []), c]);
  let compared = 0, same = 0;
  for (const pair of twins.values()) {
    if (pair.length !== 2 || !pair.every(rendered)) continue;
    compared++;
    const [a, b] = pair;
    if (a.vainqueur === b.vainqueur && a.tours === b.tours && a.empreinte !== null && a.empreinte === b.empreinte) same++;
  }
  const distinct = all.length > 0 && all.every((c) => c.coupuresHorloge !== null);
  const clock = (c: FightResult) => (c.coupuresHorloge?.nous ?? 0) + (c.coupuresHorloge?.eux ?? 0);
  const turns = all.flatMap((c) => [c.tourMaxMs.nous, c.tourMaxMs.eux]).filter((x): x is number => x !== null);
  // Mémoire gagnée par combat : (dernier − premier relevé) / combats entre les deux, par tâche ; une fuite la rend positive.
  const growth = tasks.flatMap((t) => {
    const rss = (t?.combats ?? []).map((c) => c.rssMo).filter((x): x is number => x !== null);
    return rss.length > 1 ? [(rss[rss.length - 1] - rss[0]) / (rss.length - 1)] : [];
  });
  const growthMedian = median(growth);
  const margins = ok.map(pvMargin).filter((x): x is number => x !== null);
  const guards = tasks.map((t) => t?.horlogeTourMs ?? null).filter((x): x is number => x !== null);
  return {
    attendus: TASKS * FIGHTS_PER_TASK,
    rendus: ok.length,
    bilan: { victoires: ok.filter((c) => c.vainqueur === "nous").length, defaites: ok.filter((c) => c.vainqueur === "eux").length, nuls: ok.filter((c) => c.vainqueur === "nul").length },
    dureeCombatMs: spread(later),
    transpilationMs: spread(transpile),
    echecsTranspilation: tasks.reduce((s, t) => s + (t?.transpilation.echecs ?? 0), 0),
    memoireMaxMo: memory.length ? Math.max(...memory) : null,
    demarrageTacheMs: spread(start),
    demarrageJvmMs: spread(jvm),
    vcpuSecondes: Math.round(vcpuSeconds),
    coupures: all.reduce((s, c) => s + c.coupures.nous + c.coupures.eux, 0),
    combatsCoupes: all.filter((c) => c.coupures.nous + c.coupures.eux > 0).length,
    coupuresHorloge: distinct ? all.reduce((s, c) => s + clock(c), 0) : null,
    combatsCoupesHorloge: distinct ? all.filter((c) => clock(c) > 0).length : null,
    tourMaxMs: turns.length ? Math.max(...turns) : null,
    horlogeTourMs: guards.length ? Math.min(...guards) : null,
    erreursIA: all.reduce((s, c) => s + c.erreurs.nous + c.erreurs.eux, 0),
    echecsMoteur: all.filter((c) => c.exception !== null).length,
    memoireParCombatMo: growthMedian === null ? null : Math.round(growthMedian),
    nonJoues: tasks.reduce((s, t) => s + (t?.nonJoues ?? 0), 0),
    margePv: { mediane: median(margins), min: margins.length ? Math.min(...margins) : null, max: margins.length ? Math.max(...margins) : null, n: margins.length },
    // « non » dès qu'une paire diffère (définitif) ; « oui » seulement quand toutes les paires sont comparées.
    memeGraine: { paires: pairs, comparees: compared, identiques: same, verdict: same < compared ? false : compared < pairs ? null : true },
  };
}

type PlanRow = { cle: string; adversaire?: string; camp?: number; variante?: string; paire?: number };
const tally = (cs: FightResult[]) => {
  const ok = cs.filter(rendered);
  const margins = ok.map(pvMargin).filter((x): x is number => x !== null);
  return {
    rendus: ok.length, victoires: ok.filter((c) => c.vainqueur === "nous").length, defaites: ok.filter((c) => c.vainqueur === "eux").length,
    nuls: ok.filter((c) => c.vainqueur === "nul").length, margeMediane: median(margins),
    toursMedians: median(ok.map((c) => c.tours).filter((x): x is number => x !== null)),
  };
};

/**
 * Mesures du contrôle (phase 0 de la campagne), d'après le plan rangé (`variante`, `paire`, `adversaire`, `camp` par clé) :
 * - `groupes` : bilan, marge de PV médiane et tours médians du témoin contre le miroir, du témoin contre le soigneur, de la
 *   variante contre le soigneur ;
 * - `miroir.camp1` : victoires du camp qui joue en premier dans les combats en miroir (même IA des deux côtés : écart au
 *   hasard = avantage du premier joueur, bruit de fond de la mesure) ;
 * - `paires` : combats de la variante comparés au témoin de même graine et de même camp ; `differents` (les actions diffèrent :
 *   la variante change bien le jeu), marge meilleure, moins bonne ou égale, écart moyen de marge (points).
 */
export function controlMeasures(tasks: (TaskResult | null)[], plan: PlanRow[]) {
  const rows = new Map(plan.map((p) => [p.cle, p]));
  const all = tasks.flatMap((t) => t?.combats ?? []).filter((c) => rows.has(c.cle));
  const of = (f: (p: PlanRow) => boolean) => all.filter((c) => f(rows.get(c.cle) as PlanRow));
  const base = (p: PlanRow) => p.variante === "temoin";
  const mirrors = of((p) => base(p) && p.adversaire === "miroir").filter(rendered);
  const firstWins = mirrors.filter((c) => (c.vainqueur === "nous") === (rows.get(c.cle)?.camp === 1) && c.vainqueur !== "nul").length;
  const byPair = new Map<number, { base?: FightResult; variant?: FightResult }>();
  for (const c of all) {
    const p = rows.get(c.cle) as PlanRow;
    if (typeof p.paire !== "number" || p.adversaire === "miroir" || !rendered(c)) continue;
    const e = byPair.get(p.paire) ?? {};
    if (base(p)) e.base = c; else e.variant = c;
    byPair.set(p.paire, e);
  }
  let compared = 0, different = 0, better = 0, worse = 0, sum = 0, withMargin = 0;
  for (const { base: b, variant: v } of byPair.values()) {
    if (!b || !v) continue;
    compared++;
    if (b.empreinte === null || b.empreinte !== v.empreinte) different++;
    const mb = pvMargin(b), mv = pvMargin(v);
    if (mb === null || mv === null) continue;
    withMargin++;
    sum += mv - mb;
    if (mv > mb) better++; else if (mv < mb) worse++;
  }
  return {
    groupes: {
      temoinMiroir: tally(of((p) => base(p) && p.adversaire === "miroir")),
      temoinSoigneur: tally(of((p) => base(p) && p.adversaire !== "miroir")),
      varianteSoigneur: tally(of((p) => !base(p))),
    },
    miroir: { camp1: firstWins, decides: mirrors.filter((c) => c.vainqueur !== "nul").length },
    paires: {
      comparees: compared, differents: different, meilleures: better, moinsBonnes: worse, egales: withMargin - better - worse,
      ecartMoyen: withMargin ? Math.round((sum / withMargin) * 10) / 10 : null,
    },
  };
}

/**
 * Mesures du mode `builds` : `groupes` (bilan, marge et tours par variante et adversaire, dans l'ordre du plan) et `paires`
 * (chaque variante contre le témoin de même graine, face au soigneur : marge meilleure, moins bonne, écart moyen en points).
 */
export function buildMeasures(tasks: (TaskResult | null)[], plan: PlanRow[]) {
  const rows = new Map(plan.map((p) => [p.cle, p]));
  const all = tasks.flatMap((t) => t?.combats ?? []).filter((c) => rows.has(c.cle));
  const keys = [...new Set(plan.map((p) => `${p.variante ?? ""}|${p.adversaire ?? ""}`))];
  const groupes = keys.map((k) => {
    const [variante, adversaire] = k.split("|");
    return { variante, adversaire, ...tally(all.filter((c) => { const p = rows.get(c.cle) as PlanRow; return p.variante === variante && p.adversaire === adversaire; })) };
  });
  const base = new Map<number, FightResult>();
  for (const c of all) {
    const p = rows.get(c.cle) as PlanRow;
    if (p.variante === "temoin" && typeof p.paire === "number" && rendered(c)) base.set(p.paire, c);
  }
  const names = [...new Set(plan.map((p) => p.variante).filter((v): v is string => typeof v === "string" && v !== "temoin"))];
  const paires = names.map((variante) => {
    let compared = 0, better = 0, worse = 0, sum = 0;
    for (const c of all) {
      const p = rows.get(c.cle) as PlanRow;
      const b = typeof p.paire === "number" ? base.get(p.paire) : undefined;
      if (p.variante !== variante || !b || !rendered(c)) continue;
      const mb = pvMargin(b), mv = pvMargin(c);
      if (mb === null || mv === null) continue;
      compared++;
      sum += mv - mb;
      if (mv > mb) better++; else if (mv < mb) worse++;
    }
    return { variante, comparees: compared, meilleures: better, moinsBonnes: worse, ecartMoyen: compared ? Math.round((sum / compared) * 10) / 10 : null };
  });
  return { groupes, paires };
}

/** Lignes de combat rangées dans le document (sans graine ni empreinte : inutiles à l'écran). */
export const fightRows = (tasks: (TaskResult | null)[]) =>
  tasks.flatMap((t) => t?.combats ?? []).map((c) => ({
    cle: c.cle, adversaire: c.adversaire, camp: c.camp, jumeau: c.jumeau, vainqueur: c.vainqueur, tours: c.tours, ms: c.ms,
    coupures: c.coupures.nous + c.coupures.eux,
    coupuresHorloge: c.coupuresHorloge === null ? null : c.coupuresHorloge.nous + c.coupuresHorloge.eux, exception: c.exception,
    margePv: pvMargin(c), rssMo: c.rssMo,
  }));

/** Ligne compacte d'un combat de tournoi (`TRow`) : le document en garde jusqu'à `T_MAX_FIGHTS`. */
export const tournamentRow = (c: FightResult): TRow => [
  c.cle, c.vainqueur === "nous" ? "n" : c.vainqueur === "eux" ? "e" : c.vainqueur === "nul" ? "l" : null, c.tours, pvMargin(c), c.ms,
  c.exception === null ? 0 : 1,
];

/** Résumé d'une tâche de tournoi gardé dans le document : une tâche close (`fini`, `echec`) n'est plus relue. */
export const tournamentTask = (t: TaskResult, nowMs: number) => ({
  tache: t.tache, etat: t.etat, combats: t.combats.length, erreur: cutText(t.erreur, SHORT), nonJoues: t.nonJoues ?? 0,
  vcpuS: t.debutTacheMs === null ? 0 : Math.round(Math.max(0, (t.finMs ?? nowMs) - t.debutTacheMs) / 1000 * VCPU_PER_TASK),
  memMo: Math.max(t.memoire.picRssMo ?? 0, t.memoire.picConteneurMo ?? 0),
  horloge: t.combats.reduce((s, c) => s + (c.coupuresHorloge?.nous ?? 0) + (c.coupuresHorloge?.eux ?? 0), 0),
});

// ---------------------------------------------------------------------------------------------------------------------
// Google Cloud (Cloud Run v2 par REST, jeton du compte de service des Functions ; Cloud Storage par le SDK Admin)

let credential: ReturnType<typeof applicationDefault> | null = null;

function projectId(): string {
  const p = process.env.GCLOUD_PROJECT ?? process.env.GOOGLE_CLOUD_PROJECT;
  if (!p) throw new HttpsError("internal", "Projet Google Cloud inconnu (GCLOUD_PROJECT absent).");
  return p;
}

class CloudRunError extends Error {
  constructor(readonly status: number, message: string) {
    super(message);
  }
}

/**
 * Appel à l'API Cloud Run v2 (`path` après `https://run.googleapis.com/v2/`). Erreur : `CloudRunError` (statut HTTP, ou 0 si la
 * requête n'a pas abouti : réseau, délai de 20 s dépassé).
 */
async function cloudRun(path: string, init: { method?: string; body?: unknown } = {}): Promise<any> {
  credential ??= applicationDefault();
  const { access_token } = await credential.getAccessToken();
  let res: Response;
  try {
    res = await fetch(`https://run.googleapis.com/v2/${path}`, {
      method: init.method ?? "GET",
      headers: { Authorization: `Bearer ${access_token}`, "Content-Type": "application/json" },
      body: init.body === undefined ? undefined : JSON.stringify(init.body),
      signal: AbortSignal.timeout(20_000),
    });
  } catch (e: any) {
    console.error(`Cloud Run ${path} : requête impossible`, e?.name ?? e);
    throw new CloudRunError(0, "Cloud Run injoignable.");
  }
  const body: any = await res.json().catch(() => null);
  if (!res.ok) {
    console.error(`Cloud Run ${path} : ${res.status}`, body?.error?.message ?? "");
    throw new CloudRunError(res.status, String(body?.error?.message ?? "erreur"));
  }
  return body;
}

const jobPath = () => `projects/${projectId()}/locations/${REGION}/jobs/${JOB}`;
const bucket = () => getStorage().bucket();
const objectPrefix = (id: string) => `${BUCKET_PREFIX}/${id}`;
const resultObject = (id: string, t: number) => `${objectPrefix(id)}/resultat-${t}.json`;
const inputObject = (id: string) => `${objectPrefix(id)}/entree.json.gz`;
const archiveObject = (id: string, t: number) => `${ARCHIVE_PREFIX}/${id}/t${t}.json.gz`;

/**
 * Combat archivé d'une exécution du moteur : `{fight, logs, winner, duration…}` (`Outcome.toJson()` du générateur), ou null
 * s'il n'est pas archivé. L'archive de la tâche est lue en flux, ligne par ligne (une ligne par combat), sans la tenir
 * entière en mémoire ; lecture bornée par la taille maximale d'une archive.
 */
export async function archivedFight(id: string, cle: string): Promise<unknown | null> {
  const t = taskOfKey(cle);
  if (t === null || !/^[A-Za-z0-9]{10,40}$/.test(id)) return null;
  const file = bucket().file(archiveObject(id, t));
  if (!(await file.exists())[0]) return null;
  const source = file.createReadStream({ start: 0, end: MAX_ARCHIVE_BYTES });
  const gunzip = createGunzip();
  source.on("error", (e) => gunzip.destroy(e));
  source.pipe(gunzip);
  try {
    return await findArchiveLine(gunzip, cle);
  } catch (e: any) {
    console.error(`Sonde ${id} : archive de la tâche ${t} illisible`, e?.message ?? e);
    return null;
  } finally {
    source.destroy();
    gunzip.destroy();
  }
}

/** Bornes de lecture d'une archive décompressée (contenu écrit par le conteneur, non fiable) : total et ligne d'un combat. */
export const MAX_ARCHIVE_UNZIPPED = 300_000_000;
export const MAX_ARCHIVE_LINE = 30_000_000;

/**
 * Combat de clé `cle` dans le flux décompressé d'une archive (une ligne JSON par combat, `{"cle":…,"combat":…}`), ou null.
 * Seule la ligne cherchée est gardée en mémoire : les autres sont sautées sans être accumulées. Erreur au-delà des bornes.
 */
export async function findArchiveLine(stream: AsyncIterable<Buffer>, cle: string): Promise<unknown | null> {
  const head = Buffer.from(`{"cle":${JSON.stringify(cle)},`, "utf8");
  let total = 0, start = Buffer.alloc(0), kept: Buffer[] | null = null, size = 0, skipping = false;
  for await (const chunk of stream) {
    total += chunk.length;
    if (total > MAX_ARCHIVE_UNZIPPED) throw new Error("archive décompressée trop grande");
    let rest: Buffer = chunk;
    while (rest.length) {
      const nl = rest.indexOf(10);
      const piece = nl < 0 ? rest : rest.subarray(0, nl);
      rest = nl < 0 ? Buffer.alloc(0) : rest.subarray(nl + 1);
      if (!skipping && !kept) {
        // Début de ligne : on attend assez d'octets pour reconnaître la clé.
        start = Buffer.concat([start, piece]);
        if (start.length >= head.length || nl >= 0) {
          if (start.subarray(0, head.length).equals(head)) { kept = [start]; size = start.length; } else skipping = true;
          start = Buffer.alloc(0);
        }
      } else if (kept) {
        kept.push(piece);
        size += piece.length;
        if (size > MAX_ARCHIVE_LINE) throw new Error("combat archivé trop grand");
      }
      if (nl >= 0) {
        if (kept) return JSON.parse(Buffer.concat(kept).toString("utf8"))?.combat ?? null;
        skipping = false;
      }
    }
  }
  return kept ? JSON.parse(Buffer.concat(kept).toString("utf8"))?.combat ?? null : null;
}

/** Graine d'un combat : entier de 1 à 2^31 − 1, tiré au hasard (crypto). */
const seed = () => randomInt(1, 2 ** 31 - 1);

/** Build du poireau dans son plus récent combat solo rangé (5 combats essayés). */
async function latestBuild(uid: string, leekName: string): Promise<{ build: Build; fightId: number }> {
  const { fights } = await selectFights(uid, { leekName, kind: "solo", limit: 5, scan: 50 });
  for (const d of fights) {
    const raw = await loadRawFight(Number(d.id));
    const build = raw ? buildOf(raw, leekName) : null;
    if (build) return { build, fightId: Number(d.id) };
  }
  throw new HttpsError("failed-precondition", `Aucun combat solo rangé de ${leekName} avec ses caractéristiques : lance un combat solo, puis relance la sonde.`);
}

/** Libère le verrou de la sonde `id` (s'il est encore à elle). */
async function releaseLock(id: string) {
  const db = getFirestore();
  await db.runTransaction(async (t) => {
    if ((await t.get(db.doc(LOCK))).get("id") === id) t.delete(db.doc(LOCK));
  }).catch((e) => console.error(`Sonde ${id} : verrou non levé`, e?.message ?? e));
}

/** Supprime l'entrée de la sonde (elle porte le code des IA) ; sans effet si elle n'existe pas. */
async function deleteInput(id: string) {
  await bucket().file(inputObject(id)).delete({ ignoreNotFound: true })
    .catch((e: any) => console.error(`Sonde ${id} : entrée non supprimée`, e?.message ?? e));
}

/** Annule une exécution ; vrai si l'annulation est acceptée, ou si l'exécution est déjà finie ou n'existe pas. */
async function cancelExecution(name: string): Promise<boolean> {
  try {
    await cloudRun(`${name}:cancel`, { method: "POST", body: {} });
    return true;
  } catch (e: any) {
    console.error(`Exécution ${name} : annulation refusée`, e?.message ?? e);
    try {
      return executionState(await cloudRun(name)).finie;
    } catch (w: any) {
      return w instanceof CloudRunError && w.status === 404;
    }
  }
}

/** Cherche les exécutions du job créées depuis `sinceMs` et annule celles qui tournent encore. Erreur de liste : levée. */
async function cancelRecentExecutions(sinceMs: number) {
  const list = await cloudRun(`${jobPath()}/executions?pageSize=100`);
  const recent = recentExecutions(list?.executions, sinceMs, jobPath());
  const running = recent.filter((e) => !e.finie);
  let annulees = 0;
  for (const e of running) if (await cancelExecution(e.name)) annulees++;
  return { recentes: recent.length, aAnnuler: running.length, annulees };
}

/** Met en file un relevé (ou une recherche d'exécutions) dans 30 s ; une tâche du même nom déjà en file compte comme réussie. */
async function enqueueFollow(id: string, n: number, chercher: boolean) {
  try {
    await getFunctions().taskQueue(QUEUE).enqueue(
      { probeId: id, n, ...(chercher ? { chercher: true } : {}) },
      { scheduleDelaySeconds: FOLLOW_EVERY_S, id: `${id}-${chercher ? "chercher" : "suivi"}-${n}`, dispatchDeadlineSeconds: 120 },
    );
  } catch (e: any) {
    if (!taskAlreadyExists(e)) throw e;
  }
}

const UNCERTAIN =
  "Lancement incertain (Cloud Run n'a pas répondu à temps ou était en erreur) : toute exécution créée est recherchée et " +
  "annulée. La sonde du jour est comptée ; une nouvelle sonde sera possible dans au plus 85 min.";
const NOT_CANCELLED =
  "Exécution lancée puis abandonnée, annulation non confirmée : elle est recherchée et annulée. Une nouvelle sonde sera " +
  "possible dans au plus 85 min.";

/**
 * `runEngineProbe({leekId})` (administrateur) : lance la sonde du moteur sur un poireau de l'administrateur. Rend `{id}`
 * (`engineProbes/{id}`, suivi par l'app). Refus : pas administrateur, poireau inconnu, sonde déjà en cours (`details.id`),
 * plafond du jour, pas de version en ligne, livre ou IA de test absents du commit, pas de combat solo rangé, job absent ou
 * droits Google manquants (message : quoi faire). Rien n'est facturé avant le contrôle du verrou et du plafond. Une exécution
 * créée n'est jamais laissée sans suivi : abandonnée, elle est annulée, et le verrou reste tant que l'annulation n'est pas
 * confirmée (`failurePlan`).
 */
export const runEngineProbe = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], timeoutSeconds: 300, memory: "1GiB" }, async (req) => {
  const started = Date.now();
  const uid = requireAdmin(req);
  const { leekId, mode, config } = probeParams(req.data);
  const db = getFirestore();
  const leek = config ? null : (await db.doc(`leeks/${leekId}`).get()).data();
  if (!config && (!leek || leek.ownerUid !== uid)) throw new HttpsError("not-found", "Poireau inconnu : lance une synchro.");
  const leekName = config ? "Tournoi" : String(leek?.name ?? "");
  const farmerId = Number(leek?.farmerId ?? 0);
  // Tournoi : taille et délai découlent de la configuration validée (plafonds de `tournament.ts`).
  const fightCount = config ? tournamentFights(config) : TASKS * FIGHTS_PER_TASK;
  const taskCount = config ? Math.ceil(fightCount / T_FIGHTS_PER_TASK) : TASKS;
  const deadlineMs = config ? tournamentDeadlineMs(taskCount) : FOLLOW_DEADLINE_MS;

  const ref = db.collection("engineProbes").doc();
  const quota = db.doc(`usage/engineprobes-${new Date().toISOString().slice(0, 10)}`);
  await db.runTransaction(async (t) => {
    const [l, q] = await Promise.all([t.get(db.doc(LOCK)), t.get(quota)]);
    if (Number(l.get("until") ?? 0) > Date.now()) {
      throw new HttpsError("failed-precondition", "Une sonde du moteur tourne déjà : attends sa fin.", { id: l.get("id") ?? null });
    }
    const used = Number(q.get("count") ?? 0);
    if (used >= DAILY_PROBES) throw new HttpsError("resource-exhausted", `Limite de ${DAILY_PROBES} lancements par jour atteinte.`);
    const fought = Number(q.get("combatsTournoi") ?? 0);
    if (config && fought + fightCount > T_DAILY_FIGHTS) {
      throw new HttpsError("resource-exhausted", `Limite de ${T_DAILY_FIGHTS} combats de tournoi par jour : ${fought} déjà lancés aujourd'hui.`);
    }
    t.set(quota, { count: used + 1, uid, ...(config ? { combatsTournoi: fought + fightCount } : {}) }, { merge: true });
    t.set(db.doc(LOCK), { id: ref.id, uid, until: Date.now() + deadlineMs + 10 * 60_000 });
    t.set(ref, {
      ownerUid: uid, leekId, leekName, mode, status: "preparation", error: null, createdAt: FieldValue.serverTimestamp(),
      plafonds: { taches: taskCount, combatsParTache: config ? T_FIGHTS_PER_TASK : FIGHTS_PER_TASK, vcpuParTache: VCPU_PER_TASK, delaiTacheS: TASK_TIMEOUT_S },
      ...(config ? { config, delaiMs: deadlineMs, mesures: { attendus: fightCount, rendus: 0 } } : {}),
    });
  });

  let phase: ProbePhase = "avant";
  let execution: string | null = null;
  let launchedAt = 0;
  const fail = async (e: unknown): Promise<never> => {
    let confirmed = false;
    if (phase === "lancee" && execution) {
      confirmed = await cancelExecution(execution);
    } else if (phase !== "avant") {
      // Exécution inconnue (lancement incertain, ou nom refusé) : cherchée parmi les exécutions récentes du job.
      confirmed = await cancelRecentExecutions(launchedAt).then(cancelConfirmed).catch((w: any) => {
        console.error(`Sonde ${ref.id} : recherche des exécutions impossible`, w?.message ?? w);
        return false;
      });
    }
    const plan = failurePlan(phase, confirmed);
    const message = phase === "incertain" ? UNCERTAIN
      : phase === "lancee" && !confirmed ? NOT_CANCELLED
      : e instanceof HttpsError ? e.message : "Erreur inattendue du serveur.";
    if (!(e instanceof HttpsError)) console.error(`Sonde ${ref.id} : échec (${phase})`, (e as any)?.message ?? e);
    await ref.update({
      status: "echec", error: message, endedAt: FieldValue.serverTimestamp(),
      ...(plan.chercher ? { chercherDepuis: Timestamp.fromMillis(launchedAt) } : {}),
    }).catch((w: any) => console.error(`Sonde ${ref.id} : échec non rangé`, w?.message ?? w));
    await deleteInput(ref.id);
    if (plan.rendrePlace) {
      await quota.update({ count: FieldValue.increment(-1), ...(config ? { combatsTournoi: FieldValue.increment(-fightCount) } : {}) }).catch((w: any) => console.error(`Sonde ${ref.id} : place du jour non rendue`, w?.message ?? w));
    }
    if (plan.chercher) {
      await enqueueFollow(ref.id, 1, true).catch((w: any) => console.error(`Sonde ${ref.id} : recherche des exécutions non mise en file`, w?.message ?? w));
    }
    if (plan.leverVerrou) await releaseLock(ref.id);
    if (phase !== "avant") throw new HttpsError("unavailable", message);
    throw e instanceof HttpsError ? e : new HttpsError("internal", message);
  };

  try {
    // Code d'IA : commit en ligne du compte du poireau, dans le dépôt de l'administrateur (jeton déjà chiffré).
    const online = config ? await latestOnline(uid) : latestByAccount(await accountsOf(uid), await publicationsOf(uid)).get(farmerId);
    if (!online || !/^[0-9a-f]{40}$/.test(online.commit)) {
      throw new HttpsError("failed-precondition", "Aucune version en ligne connue pour ce compte : ouvre « En ligne » (Déploiement) pour relire les publications, puis relance.");
    }
    const repo = await requireRepo(uid, true);
    const commit = await gh(repo, `/commits/${enc(online.commit)}`);
    const tree = await gh(repo, `/git/trees/${enc(String(commit?.commit?.tree?.sha ?? ""))}?recursive=1`);
    if (tree?.truncated) throw new HttpsError("failed-precondition", "Arbre du dépôt trop grand pour une seule lecture GitHub.");
    let files;
    try {
      files = engineFiles(tree?.tree ?? []);
    } catch (e: any) {
      throw new HttpsError("failed-precondition", String(e?.message ?? e));
    }
    const ai = `Main/${leekName}_Book.ts`;
    const tests = (mode !== "sonde" ? [CONTROL_HEALER] : TEST_OPPONENTS).map((name) => ({ name, ai: `Tests/${name}.ts` }));
    const needed = config ? [T_TEMPLATE, WEIGHT_LEVELS_PATH] : [ai, ...tests.map((x) => x.ai), ...(mode === "controle" ? [WEIGHT_LEVELS_PATH] : [])];
    for (const p of needed) {
      if (!files.some((f) => f.path === p)) throw new HttpsError("failed-precondition", `src/${p} absent du commit ${online.commit.slice(0, 7)} du dépôt ${repo.name}.`);
    }
    // Build avant les blobs : un échec prévisible (pas de combat solo rangé) ne relit pas tout le dépôt.
    const { build, fightId } = config ? { build: null as unknown as Build, fightId: null } : await latestBuild(uid, leekName);
    const sources = await readBlobs(repo, files, started + 150_000);
    const ours = { id: leekId ?? 0, name: leekName, farmerId, farmerName: String(leek?.farmerName ?? "Kassleek"), ai, build };
    let plan: PlannedFight[][];
    let tournament: TFight[][] | null = null;
    let tournamentSeeds: number[] = [];
    let variante: { nom: string; poids: Record<string, string>; temoin: Record<string, string> } | null = null;
    let variantes: { nom: string; detail: string }[] | null = null;
    if (config) {
      // Une IA par profil : copie du livre de test gabarit (mêmes imports relatifs), ses neuf poids aux niveaux demandés,
      // vérifiés contre WeightLevels.ts du commit (`variantSource` refuse tout niveau qui n'y est pas nommé).
      try {
        const levels = weightLevels(sources[WEIGHT_LEVELS_PATH] ?? "");
        const ais = config.profils.map((p, i) => {
          const path = `Banc/Profil_${i}.ts`;
          if (sources[path] !== undefined) throw new Error(`src/${path} existe déjà dans le dépôt`);
          try {
            sources[path] = variantSource(sources[T_TEMPLATE] ?? "", p.poids, levels);
          } catch (e: any) {
            throw new Error(`profil ${p.nom} : ${String(e?.message ?? e)}`);
          }
          return path;
        });
        tournamentSeeds = Array.from({ length: config.graines }, seed);
        tournament = tournamentPlan(config, ais, tournamentSeeds);
      } catch (e: any) {
        throw new HttpsError("failed-precondition", `Tournoi impossible : ${String(e?.message ?? e)}.`);
      }
      plan = tournament.map((fights) => fights.map(({ cle, tache, a, camp, scenario }) => ({
        cle, tache, adversaire: `${config.adversaires[a].build} · ${config.adversaires[a].profil}`, camp, jumeau: null, scenario,
      })));
    } else if (mode === "controle") {
      // Variante de profil : copie du livre à côté de lui (mêmes imports relatifs), niveaux pris dans WeightLevels.ts du commit.
      const variantAi = "Banc/Variante_offensif.ts";
      try {
        const levels = weightLevels(sources[WEIGHT_LEVELS_PATH] ?? "");
        const poids = offensiveVariant(sources[ai] ?? "", levels);
        if (sources[variantAi] !== undefined) throw new Error(`src/${variantAi} existe déjà dans le dépôt`);
        sources[variantAi] = variantSource(sources[ai], poids, levels);
        variante = { nom: "offensif", poids, temoin: profileOf(sources[ai]) ?? {} };
      } catch (e: any) {
        throw new HttpsError("failed-precondition", `Variante de profil impossible pour ${leekName} : ${String(e?.message ?? e)}.`);
      }
      plan = controlPlan(ours, tests[0], { name: "offensif", ai: variantAi }, Array.from({ length: CONTROL_BASE_FIGHTS }, seed));
    } else if (mode === "builds") {
      let variants;
      try {
        variants = buildVariants(build);
      } catch (e: any) {
        throw new HttpsError("failed-precondition", `Comparaison des builds impossible pour ${leekName} : ${String(e?.message ?? e)}.`);
      }
      variantes = variants.map(({ nom, detail }) => ({ nom, detail }));
      plan = buildsPlan(ours, tests[0], variants, Array.from({ length: BUILD_SEEDS }, seed));
    } else {
      plan = probePlan(ours, tests, Array.from({ length: TASKS * FIGHTS_PER_TASK }, seed));
    }

    // Entrée et adresses signées propres à la sonde (lecture de l'entrée, écriture d'un résultat par tâche), 90 min (tournoi :
    // son délai plus 30 min, 11 h 30 au plus). Le plafond de dépense suppose `--parallelism 8` et `--max-retries 0` du job
    // (`.github/workflows/moteur.yml`). Écriture
    // bornée par Cloud Storage : l'en-tête signé `x-goog-content-length-range` refuse plus de MAX_RESULT_BYTES octets.
    const b = bucket();
    const expires = Date.now() + (config ? deadlineMs + 30 * 60_000 : URL_TTL_MS);
    let inputUrl: string, outputs: string[], archives: string[];
    try {
      outputs = await Promise.all(plan.map((_, t) => b.file(resultObject(ref.id, t)).getSignedUrl({
        version: "v4", action: "write", expires, contentType: "application/json", extensionHeaders: { [RESULT_RANGE_HEADER]: RESULT_RANGE },
      }).then(([u]) => u)));
      // Archive des combats de chaque tâche (déroulé et journaux), gardée : écriture bornée de la même façon.
      archives = await Promise.all(plan.map((_, t) => b.file(archiveObject(ref.id, t)).getSignedUrl({
        version: "v4", action: "write", expires, contentType: "application/gzip", extensionHeaders: { [RESULT_RANGE_HEADER]: ARCHIVE_RANGE },
      }).then(([u]) => u)));
      const input = gzipSync(Buffer.from(JSON.stringify(probeInput(ref.id, online.commit, sources, plan, outputs, archives)), "utf8"));
      const entree = b.file(inputObject(ref.id));
      await entree.save(input, { contentType: "application/gzip", resumable: false });
      [inputUrl] = await entree.getSignedUrl({ version: "v4", action: "read", expires });
    } catch (e: any) {
      console.error(`Sonde ${ref.id} : Cloud Storage`, e?.message ?? e);
      throw new HttpsError("failed-precondition", NO_SIGN);
    }

    let op: any;
    launchedAt = Date.now();
    try {
      op = await cloudRun(`${jobPath()}:run`, { method: "POST", body: runBody(inputUrl, plan.length) });
    } catch (e: any) {
      if (!(e instanceof CloudRunError)) throw e;
      if (launchFailure(e.status) === "incertain") {
        phase = "incertain";
        throw e;
      }
      throw new HttpsError("failed-precondition", runRefusal(e.status, e.message), { reason: e.status === 404 ? "no-job" : "cloud-run" });
    }
    phase = "lancee";
    const name = op?.metadata?.name;
    if (!isOwnExecution(name, jobPath())) throw new HttpsError("internal", "Cloud Run n'a pas rendu l'exécution lancée.");
    execution = name;
    await ref.update({
      status: "en_cours", commit: online.commit, sha7: online.commit.slice(0, 7), version: Number.isInteger(online.number) ? online.number : null, repo: repo.name, combatSource: fightId, execution,
      launchedAt: Timestamp.fromMillis(launchedAt), archives: true,
      // Tournoi : plan et combats en JSON compact (jusqu'à 1 000 lignes : pas de tableau d'objets indexé par Firestore).
      ...(tournament
        ? { planJson: JSON.stringify(tournament.flat().map(({ cle, b, p, a, g }): TPlanRow => [cle, b, p, a, g])), combatsJson: "[]", graines: tournamentSeeds }
        : {
          plan: plan.flat().map(({ cle, tache, adversaire, camp, jumeau, variante: v, paire }) => ({
            cle, tache, adversaire, camp, jumeau, ...(v !== undefined ? { variante: v, paire: paire ?? null } : {}),
          })),
        }),
      ...(variante ? { variante } : {}),
      ...(variantes ? { variantes } : {}),
    });
    // Sans suivi, personne ne relèverait l'exécution : un échec ici passe par `fail`, qui l'annule.
    await enqueueFollow(ref.id, 1, false);
    return { id: ref.id };
  } catch (e) {
    return fail(e);
  }
});

/** Résultat rangé d'une tâche dans Cloud Storage, validé ; null s'il n'existe pas encore ; `{error}` s'il est refusé. */
async function readTask(id: string, t: number, expected: string[]) {
  const file = bucket().file(resultObject(id, t));
  const [exists] = await file.exists();
  if (!exists) return null;
  // Lecture bornée (MAX_RESULT_BYTES + 1 octets au plus) : un objet remplacé entre deux appels ne fait pas lire plus.
  const [bytes] = await file.download({ start: 0, end: MAX_RESULT_BYTES });
  if (bytes.length > MAX_RESULT_BYTES) return { error: `Tâche ${t} : résultat de plus de ${MAX_RESULT_BYTES} octets.` };
  let raw: unknown;
  try {
    raw = JSON.parse(bytes.toString("utf8"));
  } catch {
    return { error: `Tâche ${t} : JSON invalide.` };
  }
  return checkTaskResult(raw, t, expected);
}

/**
 * Relève l'exécution et les résultats d'une sonde. `fini` : la sonde est close (terminée, ou hors délai) ; `leverVerrou` : aucune
 * exécution ne tourne plus (finie, ou annulation confirmée).
 */
async function followOnce(id: string): Promise<{ fini: boolean; leverVerrou: boolean }> {
  const ref = getFirestore().doc(`engineProbes/${id}`);
  const s = (await ref.get()).data();
  if (!s || s.status !== "en_cours") return { fini: true, leverVerrou: true };
  if (s.mode === "tournoi") return followTournament(id, s);
  const launchedAt = s.launchedAt?.toMillis?.() ?? 0;
  const plan: ({ tache: number } & PlanRow)[] = Array.isArray(s.plan) ? s.plan : [];
  const twinPairs = new Set(plan.map((p: any) => p?.jumeau).filter((j: unknown) => typeof j === "string")).size;
  const tasks: (TaskResult | null)[] = [];
  const errors: string[] = [];
  for (let t = 0; t < TASKS; t++) {
    const r = await readTask(id, t, plan.filter((p) => p.tache === t).map((p) => p.cle));
    if (r && "error" in r) errors.push(r.error);
    tasks.push(r && "result" in r ? r.result : null);
  }
  const state = executionState(await cloudRun(String(s.execution)));
  const late = Date.now() - launchedAt > FOLLOW_DEADLINE_MS;
  const done = state.finie || late;
  const stopped = state.finie || (late && (await cancelExecution(String(s.execution))));
  const failed = tasks.map((t, i) => (t?.etat === "echec" ? `Tâche ${i} : ${t.erreur ?? "échec"}` : null)).filter((x): x is string => x !== null);
  if (done) {
    if (state.echouees) failed.push(`${state.echouees} tâche(s) en échec selon Cloud Run : voir les journaux du job.`);
    tasks.forEach((t, i) => { if (!t) failed.push(`Tâche ${i} : aucun résultat.`); });
  }
  const error = late && !state.finie
    ? (stopped ? "Délai dépassé : exécution annulée." : "Délai dépassé, annulation non confirmée : exécution recherchée et annulée.")
    : [...errors, ...failed].slice(0, 6).join(" ") || null;
  await ref.update({
    taches: tasks.map((t, i) => ({ tache: i, etat: t?.etat ?? null, combats: t?.combats.length ?? 0, erreur: t?.erreur ?? null })),
    execution_etat: state,
    mesures: probeMeasures(tasks, launchedAt, Date.now(), twinPairs),
    ...(s.mode === "controle" ? { controle: controlMeasures(tasks, plan) } : {}),
    ...(s.mode === "builds" ? { builds: buildMeasures(tasks, plan) } : {}),
    combats: fightRows(tasks),
    error,
    ...(done ? { status: "terminee", endedAt: FieldValue.serverTimestamp() } : {}),
    ...(done && !stopped ? { chercherDepuis: Timestamp.fromMillis(launchedAt) } : {}),
  });
  // L'entrée porte le code des IA : supprimée dès la fin (les résultats restent jusqu'à la règle de cycle de vie du bucket).
  if (done) await deleteInput(id);
  if (done && !stopped) await enqueueFollow(id, 1, true);
  return { fini: done, leverVerrou: stopped };
}

const parseRows = <T>(v: unknown): T[] => {
  try {
    const x = JSON.parse(typeof v === "string" ? v : "[]");
    return Array.isArray(x) ? x : [];
  } catch {
    return [];
  }
};

/**
 * Relevé d'un tournoi (jusqu'à 200 tâches sur plusieurs heures) : une seule liste des résultats présents dans Cloud Storage,
 * puis lecture des seules tâches qui ne sont pas closes dans le document ; les combats déjà rangés des tâches closes sont gardés.
 * Clos quand l'exécution est finie ou après `delaiMs` (l'exécution est alors annulée, les combats rendus restent).
 */
async function followTournament(id: string, s: FirebaseFirestore.DocumentData): Promise<{ fini: boolean; leverVerrou: boolean }> {
  const ref = getFirestore().doc(`engineProbes/${id}`);
  const launchedAt = s.launchedAt?.toMillis?.() ?? 0;
  const plan = parseRows<TPlanRow>(s.planJson);
  const count = int(s.plafonds?.taches, 1, 1000) ?? 0;
  const keys = new Map<number, string[]>();
  for (const p of plan) {
    const t = Number(/^t(\d+)-/.exec(String(p[0]))?.[1] ?? -1);
    keys.set(t, [...(keys.get(t) ?? []), p[0]]);
  }
  const previous: any[] = Array.isArray(s.taches) ? s.taches : [];
  const taches = Array.from({ length: count }, (_, t) => previous[t] ?? { tache: t, etat: null, combats: 0, erreur: null });
  let rows = parseRows<TRow>(s.combatsJson);
  // Graines du tournoi par indice (4e champ du plan) : avec le commit et les builds, elles suffisent à rejouer un combat à
  // l'identique. Un tournoi lancé avant leur rangement les retrouve dans les résultats des tâches.
  const seedOf = new Map(plan.map((p) => [p[0], p[4]]));
  const graines: (number | null)[] = Array.from({ length: Math.max(0, ...plan.map((p) => p[4] + 1)) }, (_, g) => int(s.graines?.[g], 1, 2 ** 31) ?? null);
  const before = JSON.stringify(graines);
  const learn = (cs: FightResult[]) => { for (const c of cs) { const g = seedOf.get(c.cle); if (g !== undefined && c.graine) graines[g] = c.graine; } };
  const [files] = await bucket().getFiles({ prefix: `${objectPrefix(id)}/resultat-`, maxResults: 1000 });
  const present = new Set(files.map((f) => Number(/resultat-(\d+)\.json$/.exec(f.name)?.[1] ?? -1)));
  const todo = taches.filter((t) => present.has(t.tache) && t.etat !== "fini" && t.etat !== "echec").map((t) => t.tache as number);
  const errors: string[] = [];
  const now = Date.now();
  for (let i = 0; i < todo.length; i += 8) {
    const read = await Promise.all(todo.slice(i, i + 8).map(async (t) => ({ t, r: await readTask(id, t, keys.get(t) ?? []) })));
    for (const { t, r } of read) {
      if (r && "error" in r) errors.push(r.error);
      if (!r || !("result" in r)) continue;
      taches[t] = tournamentTask(r.result, now);
      learn(r.result.combats);
      const own = new Set(keys.get(t) ?? []);
      rows = rows.filter((x) => !own.has(x[0])).concat(r.result.combats.map(tournamentRow));
    }
  }
  // Graines encore inconnues : relire une tâche déjà close qui en a joué une (8 lectures au plus par relevé).
  const missing = graines.flatMap((v, g) => (v === null ? [g] : [])).flatMap((g) => {
    const t = [...keys.entries()].find(([task, ks]) => present.has(task) && !todo.includes(task) && ks.some((k) => seedOf.get(k) === g))?.[0];
    return t === undefined ? [] : [t];
  }).slice(0, 8);
  for (const t of new Set(missing)) {
    const r = await readTask(id, t, keys.get(t) ?? []);
    if (r && "result" in r) learn(r.result.combats);
  }
  const state = executionState(await cloudRun(String(s.execution)));
  const late = Date.now() - launchedAt > (int(s.delaiMs, 1, 24 * 3600_000) ?? FOLLOW_DEADLINE_MS);
  const done = state.finie || late;
  const stopped = state.finie || (late && (await cancelExecution(String(s.execution))));
  const failed = taches.filter((t) => t.etat === "echec").map((t) => `Tâche ${t.tache} : ${t.erreur ?? "échec"}`);
  if (done) {
    if (state.echouees) failed.push(`${state.echouees} tâche(s) en échec selon Cloud Run : voir les journaux du job.`);
    const silent = taches.filter((t) => t.etat === null).length;
    if (silent) failed.push(`${silent} tâche(s) sans résultat.`);
  }
  const error = late && !state.finie
    ? (stopped ? "Délai dépassé : exécution annulée, les combats rendus sont gardés." : "Délai dépassé, annulation non confirmée : exécution recherchée et annulée.")
    : [...errors, ...failed].slice(0, 6).join(" ") || null;
  // Rien de neuf (aucune tâche relue, même état d'exécution) : pas d'écriture, l'écran n'est pas rafraîchi pour rien.
  if (!done && !todo.length && before === JSON.stringify(graines) && JSON.stringify(state) === JSON.stringify(s.execution_etat ?? null)) return { fini: false, leverVerrou: false };
  await ref.update({
    taches, execution_etat: state, mesures: tournamentProgress(taches, rows, plan.length),
    tournoi: tournamentMeasures(plan, rows, s.config ?? { builds: [], profils: [], adversaires: [] }),
    combatsJson: JSON.stringify(rows), graines, error,
    ...(done ? { status: "terminee", endedAt: FieldValue.serverTimestamp() } : {}),
    ...(done && !stopped ? { chercherDepuis: Timestamp.fromMillis(launchedAt) } : {}),
  });
  if (done) await deleteInput(id);
  if (done && !stopped) await enqueueFollow(id, 1, true);
  return { fini: done, leverVerrou: stopped };
}

/** Publication la plus récente de l'administrateur, tous comptes confondus : le code d'IA joué par un tournoi. */
async function latestOnline(uid: string) {
  const all = [...latestByAccount(await accountsOf(uid), await publicationsOf(uid)).values()];
  return all.sort((a, b) => b.published_at - a.published_at)[0];
}

/**
 * `engineTournamentOptions()` (administrateur) : ce que l'écran du tournoi propose, lu dans le dépôt d'IA au commit en ligne le
 * plus récent : niveaux nommés de chaque poids (`WeightLevels.ts`), profils des robots de test (`Tests/Test_*.ts`), configuration
 * par défaut et plafonds. Ne lance rien et ne facture rien.
 */
export const engineTournamentOptions = onCall({ secrets: [LEEKWARS_GITHUB_TOKEN, ACCOUNTS_KEY], timeoutSeconds: 120 }, async (req) => {
  const uid = requireAdmin(req);
  const online = await latestOnline(uid);
  if (!online || !/^[0-9a-f]{40}$/.test(online.commit)) {
    throw new HttpsError("failed-precondition", "Aucune version en ligne connue : ouvre « En ligne » (Déploiement) pour relire les publications.");
  }
  const repo = await requireRepo(uid, true);
  const commit = await gh(repo, `/commits/${enc(online.commit)}`);
  const tree = await gh(repo, `/git/trees/${enc(String(commit?.commit?.tree?.sha ?? ""))}?recursive=1`);
  let files;
  try {
    files = engineFiles(tree?.tree ?? []).filter((f) => f.path === WEIGHT_LEVELS_PATH || /^(Tests\/Test_[A-Za-z0-9]{1,24}|Main\/[A-Za-z0-9]{1,24}_Book)\.ts$/.test(f.path)).slice(0, 40);
  } catch (e: any) {
    throw new HttpsError("failed-precondition", String(e?.message ?? e));
  }
  const sources = await readBlobs(repo, files, Date.now() + 60_000);
  const levels = weightLevels(sources[WEIGHT_LEVELS_PATH] ?? "");
  const niveaux = Object.fromEntries(WEIGHTS.map((k) => [k, levels[PROFILE_TABLES[k]] ?? []]));
  const profils = Object.entries(sources).flatMap(([path, source]) => {
    // Modèles de profil : robots de test (`Tests/Test_<Nom>.ts`) et livres des poireaux (`Main/<Nom>_Book.ts`).
    const nom = /^Tests\/Test_([A-Za-z0-9]+)\.ts$/.exec(path)?.[1] ?? /^Main\/([A-Za-z0-9]+)_Book\.ts$/.exec(path)?.[1];
    const poids = nom ? profileOf(source) : null;
    return nom && poids && WEIGHTS.every((k) => niveaux[k].includes(poids[k])) ? [{ nom, poids }] : [];
  }).sort((a, b) => a.nom.localeCompare(b.nom));
  if (!profils.length || !sources[T_TEMPLATE]) {
    throw new HttpsError("failed-precondition", `src/${T_TEMPLATE} ou src/${WEIGHT_LEVELS_PATH} illisible au commit ${online.commit.slice(0, 7)} du dépôt ${repo.name}.`);
  }
  return {
    sha7: online.commit.slice(0, 7), niveaux, profils, defaut: defaultConfig(profils), reglages: readyConfigs(profils),
    plafonds: {
      combats: T_MAX_FIGHTS, combatsParJour: T_DAILY_FIGHTS, graines: T_MAX_SEEDS, builds: T_MAX_BUILDS, profils: T_MAX_PROFILES,
      adversaires: T_MAX_OPPONENTS, combatsParTache: T_FIGHTS_PER_TASK, tachesEnParallele: PARALLELISM, coutCombat: T_FIGHT_COST,
      grainesParDefaut: DEFAULT_SEEDS,
    },
  };
});

/**
 * Recherche des exécutions d'une sonde abandonnée (lancement incertain, annulation non confirmée) : annule celles qui tournent.
 * Close dès qu'une annulation est confirmée, ou après `SEARCH_MS`. Le verrou n'est jamais levé ici : il expire seul.
 */
async function searchOnce(id: string): Promise<boolean> {
  const ref = getFirestore().doc(`engineProbes/${id}`);
  const since = (await ref.get()).get("chercherDepuis")?.toMillis?.();
  if (typeof since !== "number") return true;
  const r = await cancelRecentExecutions(since);
  const confirmed = cancelConfirmed(r);
  await ref.update({ recherche: { ...r, confirmee: confirmed, le: FieldValue.serverTimestamp() } });
  return confirmed || Date.now() - since > SEARCH_MS;
}

/** Suivi d'une sonde (Cloud Tasks) : relevé (ou recherche d'exécutions), puis nouveau passage dans 30 s tant qu'il le faut. */
export const followEngineProbe = onTaskDispatched<{ probeId: string; n: number; chercher?: boolean }>(
  { timeoutSeconds: 120, memory: "512MiB", retryConfig: { maxAttempts: 3, minBackoffSeconds: 30 }, rateLimits: { maxConcurrentDispatches: 2 } },
  async (req) => {
    const id = String(req.data?.probeId ?? "");
    const n = int(req.data?.n, 1, 10_000) ?? 1;
    const search = req.data?.chercher === true;
    if (!/^[A-Za-z0-9]{10,40}$/.test(id)) return;
    try {
      // Relevé idempotent : un nouvel essai après un échec de la mise en file le refait sans dommage.
      if (search) {
        if (!(await searchOnce(id))) await enqueueFollow(id, n + 1, true);
        return;
      }
      const r = await followOnce(id);
      if (!r.fini) await enqueueFollow(id, n + 1, false);
      if (r.fini && r.leverVerrou) await releaseLock(id);
    } catch (e: any) {
      console.error(`Sonde ${id} : ${search ? "recherche" : "relevé"} ${n} en échec`, e?.message ?? e);
      if (req.retryCount + 1 < 3) throw e;
      if (search) return; // Verrou : expire seul.
      // Dernier essai : la sonde est close en erreur plutôt que laissée « en cours », son entrée supprimée, son exécution annulée ;
      // le verrou n'est levé que si l'annulation est confirmée, sinon l'exécution est recherchée.
      const ref = getFirestore().doc(`engineProbes/${id}`);
      const s = (await ref.get().catch(() => null))?.data();
      const execution = s?.execution;
      const stopped = typeof execution === "string" && execution !== "" && (await cancelExecution(execution));
      await ref.update({
        status: "echec", error: e instanceof CloudRunError ? runRefusal(e.status, e.message) : "Suivi de la sonde impossible : voir les journaux des Functions.",
        endedAt: FieldValue.serverTimestamp(),
        ...(!stopped && s?.launchedAt ? { chercherDepuis: s.launchedAt } : {}),
      }).catch((w: any) => console.error(`Sonde ${id} : échec non rangé`, w?.message ?? w));
      await deleteInput(id);
      if (stopped) await releaseLock(id);
      else await enqueueFollow(id, 1, true).catch((w: any) => console.error(`Sonde ${id} : recherche non mise en file`, w?.message ?? w));
    }
  },
);
