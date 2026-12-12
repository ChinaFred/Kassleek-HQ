import { HttpsError } from "firebase-functions/v2/https";
import { capitalPrice, baseStat } from "./capital";

/**
 * Tournoi d'archétypes (analyse de sensibilité des profils et des builds, ADR-005) : fonctions pures, testées par
 * `test/tournament.test.js`. Chaque candidat (un build × un profil) joue chaque adversaire (un build et un profil choisis) sur
 * les mêmes graines, camp de départ alterné par graine. Tout se règle depuis l'écran (builds, profils, adversaires, graines) :
 * la configuration vient donc de l'appelant et est entièrement validée et bornée ici. Les poids d'un profil sont des niveaux
 * nommés de `WeightLevels.ts`, vérifiés contre le commit au lancement (`variantSource`) : aucun texte libre n'entre dans le code
 * des IA. Les noms ne servent qu'à l'affichage.
 */

/** Plafonds durs d'un tournoi. `PARALLELISM` : tâches simultanées du job (`--parallelism` de `.github/workflows/moteur.yml`). */
export const T_MAX_FIGHTS = 1000;
export const T_MAX_SEEDS = 40;
export const T_MAX_BUILDS = 8;
export const T_MAX_PROFILES = 10;
export const T_MAX_OPPONENTS = 8;
export const T_FIGHTS_PER_TASK = 5;
export const PARALLELISM = 8;
/** Combats de tournoi lancés par jour (UTC), pour tout HQ. */
export const T_DAILY_FIGHTS = 1200;
/** Durée la plus longue d'un tournoi (adresses signées : 30 min de plus, sous les 12 h d'une signature sans fichier de clé) : au-delà, le suivi annule l'exécution et garde les résultats rendus. */
export const T_MAX_DEADLINE_MS = 11 * 3600_000;
/** Coût estimé d'un combat (dollars), d'après les exécutions du 2026-12-12 : sonde de GrosPoivreau, contrôle de Kassbi. */
export const T_FIGHT_COST = [0.009, 0.018];
/** Livre de test qui déclare les neuf poids : gabarit des profils du tournoi. */
export const T_TEMPLATE = "Tests/Test_Equilibre.ts";
export const WEIGHTS = ["attack", "kill", "defense", "shield", "selfHeal", "allyHeal", "allyBoost", "progress", "survival"] as const;

const STATS = {
  level: [1, 301], life: [1, 20_000], tp: [1, 40], mp: [0, 20], strength: [-1000, 3000], agility: [-1000, 3000], wisdom: [-1000, 3000],
  resistance: [-1000, 3000], science: [-1000, 3000], magic: [-1000, 3000], frequency: [0, 3000], cores: [1, 20], ram: [1, 20],
} as const;
type Stat = keyof typeof STATS;
/** `seul` : build ou profil d'adversaire seulement, qui ne fait pas de candidat. */
export type TBuild = { nom: string; seul?: boolean } & Record<Stat, number> & { weapons: number[]; chips: number[] };
export type TProfile = { nom: string; seul?: boolean; poids: Record<string, string> };
export type TConfig = { graines: number; builds: TBuild[]; profils: TProfile[]; adversaires: { build: string; profil: string }[] };

const NAME = /^[\p{L}\p{N}][\p{L}\p{N} _+.-]{0,23}$/u;
const LEVEL = /^[A-Za-z_][A-Za-z0-9_]{0,40}$/;
const int = (v: unknown, min: number, max: number): number | null =>
  typeof v === "number" && Number.isSafeInteger(v) && v >= min && v <= max ? v : null;
const obj = (v: unknown): Record<string, unknown> | null => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null);
const bad = (m: string): never => { throw new HttpsError("invalid-argument", m); };

function list(v: unknown, max: number, what: string): Record<string, unknown>[] {
  if (!Array.isArray(v) || v.length < 1 || v.length > max) bad(`${what} : 1 à ${max} attendus.`);
  return (v as unknown[]).map((x) => obj(x) ?? bad(`${what} : entrée illisible.`));
}
function name(v: unknown, seen: Set<string>, what: string): string {
  if (typeof v !== "string" || !NAME.test(v)) bad(`${what} : nom de 1 à 24 lettres, chiffres, espaces ou + - _ . attendu.`);
  const n = v as string;
  if (seen.has(n)) bad(`${what} : le nom « ${n} » est pris deux fois.`);
  seen.add(n);
  return n;
}
function ids(v: unknown, min: number, max: number, what: string): number[] {
  if (!Array.isArray(v) || v.length < min || v.length > max) bad(`${what} : ${min} à ${max} objets attendus.`);
  const out = (v as unknown[]).map((x) => int(x, 1, 1_000_000) ?? bad(`${what} : identifiant d'objet illisible.`));
  if (new Set(out).size !== out.length) bad(`${what} : un objet est pris deux fois.`);
  return out;
}

/** Configuration d'un tournoi envoyée par l'écran, validée et bornée ; tout champ inattendu est ignoré. Erreur lisible sinon. */
export function tournamentConfig(raw: unknown): TConfig {
  const o = obj(raw) ?? bad("Configuration du tournoi attendue.");
  const graines = int(o.graines, 1, T_MAX_SEEDS) ?? bad(`Graines par duel : 1 à ${T_MAX_SEEDS}.`);
  const buildNames = new Set<string>(), profileNames = new Set<string>();
  const builds = list(o.builds, T_MAX_BUILDS, "Builds").map((b) => {
    const nom = name(b.nom, buildNames, "Build");
    const stats = Object.fromEntries((Object.keys(STATS) as Stat[]).map((k) => [
      k, int(b[k], STATS[k][0], STATS[k][1]) ?? bad(`Build ${nom} : ${k} entre ${STATS[k][0]} et ${STATS[k][1]} attendu.`),
    ])) as Record<Stat, number>;
    return { nom, ...(b.seul === true ? { seul: true } : {}), ...stats, weapons: ids(b.weapons, 1, 6, `Armes du build ${nom}`), chips: ids(b.chips, 0, 20, `Puces du build ${nom}`) };
  });
  const profils = list(o.profils, T_MAX_PROFILES, "Profils").map((p) => {
    const nom = name(p.nom, profileNames, "Profil");
    const w = obj(p.poids) ?? bad(`Profil ${nom} : poids attendus.`);
    const poids = Object.fromEntries(WEIGHTS.map((k) => {
      const level = w[k];
      if (typeof level !== "string" || !LEVEL.test(level)) bad(`Profil ${nom} : niveau du poids ${k} attendu.`);
      return [k, level as string];
    }));
    return { nom, ...(p.seul === true ? { seul: true } : {}), poids };
  });
  if (!builds.some((b) => !b.seul) || !profils.some((p) => !p.seul)) bad("Il faut au moins un build et un profil candidats (pas seulement d'adversaire).");
  const seen = new Set<string>();
  const adversaires = list(o.adversaires, T_MAX_OPPONENTS, "Adversaires").map((a) => {
    const build = String(a.build ?? ""), profil = String(a.profil ?? "");
    if (!buildNames.has(build) || !profileNames.has(profil)) bad("Adversaires : build ou profil inconnu.");
    if (seen.has(`${build}|${profil}`)) bad(`Adversaires : ${build} · ${profil} est pris deux fois.`);
    seen.add(`${build}|${profil}`);
    return { build, profil };
  });
  const total = builds.filter((b) => !b.seul).length * profils.filter((p) => !p.seul).length * adversaires.length * graines;
  if (total > T_MAX_FIGHTS) bad(`${total} combats demandés : ${T_MAX_FIGHTS} au plus par tournoi (moins de graines, de builds, de profils ou d'adversaires).`);
  return { graines, builds, profils, adversaires };
}

/** Nombre de combats d'une configuration validée. */
export const tournamentFights = (c: TConfig) => c.builds.filter((b) => !b.seul).length * c.profils.filter((p) => !p.seul).length * c.adversaires.length * c.graines;

/** Délai d'un tournoi de `tasks` tâches : 60 min par vague de `PARALLELISM` tâches, plus 15 min, borné. */
export const tournamentDeadlineMs = (tasks: number) => Math.min(T_MAX_DEADLINE_MS, (Math.ceil(tasks / PARALLELISM) * 60 + 15) * 60_000);

/** Capital que coûte un build sans composants (caractéristiques au-dessus de la base de son niveau) : repère d'équité entre builds. */
export function buildCapital(b: TBuild): number {
  let total = 0;
  for (const k of Object.keys(STATS) as Stat[]) {
    if (k === "level") continue;
    const added = b[k] - baseStat(k, b.level);
    if (added <= 0) continue;
    // `capitalPrice` avance par paliers : on paie tant que le gain n'atteint pas l'ajout voulu.
    total += capitalPrice(k, 0, added).cost;
  }
  return total;
}

/** Combat prévu d'un tournoi : indices du build et du profil candidats, de l'adversaire et de la graine. */
export type TFight = { cle: string; tache: number; b: number; p: number; a: number; g: number; camp: 1 | 2; scenario: Record<string, unknown> };

const entity = (id: number, nom: string, ai: string, b: TBuild) => {
  const { nom: _n, seul: _s, ...stats } = b;
  return { id, name: nom, type: 0, farmer: id, ai, ...stats, component_templates: [], skin: 1 };
};

/**
 * Plan d'un tournoi : pour chaque graine, chaque candidat (build × profil) contre chaque adversaire, à la même graine et au même
 * camp (pair : camp 1, impair : camp 2) : dans une graine, seuls le build et le profil du candidat diffèrent. `ais[i]` : chemin de
 * l'IA du profil `i`. Combats rangés graine par graine, en tâches de `T_FIGHTS_PER_TASK` : un tournoi interrompu garde des graines
 * entières.
 */
export function tournamentPlan(c: TConfig, ais: string[], seeds: number[]): TFight[][] {
  if (seeds.length !== c.graines || seeds.some((s) => int(s, 1, 2 ** 31 - 1) === null)) throw new Error("graines invalides");
  if (ais.length !== c.profils.length) throw new Error("une IA par profil");
  const bi = new Map(c.builds.map((b, i) => [b.nom, i])), pi = new Map(c.profils.map((p, i) => [p.nom, i]));
  const plan: TFight[][] = [];
  let n = 0;
  for (let g = 0; g < c.graines; g++) {
    const camp: 1 | 2 = g % 2 === 0 ? 1 : 2;
    for (let b = 0; b < c.builds.length; b++) for (let p = 0; p < c.profils.length; p++) for (let a = 0; a < c.adversaires.length; a++) {
      if (c.builds[b].seul || c.profils[p].seul) continue;
      const rb = bi.get(c.adversaires[a].build) as number, rp = pi.get(c.adversaires[a].profil) as number;
      const us = entity(1, "Candidat", ais[p], c.builds[b]), them = entity(2, "Adversaire", ais[rp], c.builds[rb]);
      const [t1, t2] = camp === 1 ? [us, them] : [them, us];
      const t = Math.floor(n / T_FIGHTS_PER_TASK);
      if (!plan[t]) plan[t] = [];
      plan[t].push({
        cle: `t${t}-c${plan[t].length}`, tache: t, b, p, a, g, camp,
        scenario: {
          farmers: [{ id: t1.farmer, name: t1.name, country: "fr" }, { id: t2.farmer, name: t2.name, country: "fr" }],
          teams: [{ id: 1, name: t1.name }, { id: 2, name: t2.name }],
          random_seed: seeds[g], max_turns: 64, type: 0, context: 2,
          entities: [[{ ...t1, team: 1 }], [{ ...t2, team: 2 }]],
        },
      });
      n++;
    }
  }
  return plan;
}

/** Ligne de combat d'un tournoi, rangée compacte : clé, vainqueur (`n`ous, `e`ux, nu`l`, null), tours, marge de PV, durée (ms), échec du moteur. */
export type TRow = [cle: string, vainqueur: "n" | "e" | "l" | null, tours: number | null, marge: number | null, ms: number | null, echec: 0 | 1];
/** Ligne du plan rangée compacte : clé, build, profil, adversaire, graine. */
export type TPlanRow = [cle: string, b: number, p: number, a: number, g: number];

const median = (xs: number[]): number | null => {
  if (!xs.length) return null;
  const s = [...xs].sort((x, y) => x - y), m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
};

/** Bilan d'un groupe de combats : rendus, victoires, défaites, nuls, score (victoire 1, nul ½, en %), marge de PV et tours médians. */
function tally(rows: TRow[]) {
  const ok = rows.filter((r) => r[1] !== null && r[5] === 0);
  const v = ok.filter((r) => r[1] === "n").length, d = ok.filter((r) => r[1] === "e").length, n = ok.length - v - d;
  return {
    r: ok.length, v, d, n, score: ok.length ? Math.round(((v + n / 2) / ok.length) * 1000) / 10 : null,
    marge: median(ok.map((r) => r[3]).filter((x): x is number => x !== null)),
    tours: median(ok.map((r) => r[2]).filter((x): x is number => x !== null)),
  };
}

/**
 * Mesures d'un tournoi d'après le plan et les combats rendus. Chaque tableau porte les indices de ses axes (`b` build, `p` profil,
 * `a` adversaire) et un bilan (`tally`) : `candidats` (build × profil, tous adversaires), `builds`, `profils`, `adversaires`,
 * `buildAdversaire` et `profilAdversaire` (qui bat qui), `buildProfil` vide (c'est `candidats`). Un combat où candidat et
 * adversaire sont identiques (même build, même profil) mesure le bruit : il compte dans `miroirs`, pas ailleurs.
 */
export function tournamentMeasures(plan: TPlanRow[], rows: TRow[], c: Pick<TConfig, "builds" | "profils" | "adversaires">) {
  const byKey = new Map(rows.map((r) => [r[0], r]));
  const bi = new Map(c.builds.map((b, i) => [b.nom, i])), pi = new Map(c.profils.map((p, i) => [p.nom, i]));
  const mirror = (p: TPlanRow) => bi.get(c.adversaires[p[3]]?.build) === p[1] && pi.get(c.adversaires[p[3]]?.profil) === p[2];
  const played = plan.filter((p) => byKey.has(p[0]));
  const fair = played.filter((p) => !mirror(p));
  const group = (axes: ("b" | "p" | "a")[]) => {
    const pos = { b: 1, p: 2, a: 3 } as const;
    const groups = new Map<string, { key: Record<string, number>; rows: TRow[] }>();
    for (const p of fair) {
      const key = Object.fromEntries(axes.map((x) => [x, p[pos[x]]]));
      const k = axes.map((x) => p[pos[x]]).join("|");
      if (!groups.has(k)) groups.set(k, { key, rows: [] });
      (groups.get(k) as { rows: TRow[] }).rows.push(byKey.get(p[0]) as TRow);
    }
    return [...groups.values()].map((x) => ({ ...x.key, ...tally(x.rows) }));
  };
  return {
    candidats: group(["b", "p"]), builds: group(["b"]), profils: group(["p"]), adversaires: group(["a"]),
    buildAdversaire: group(["b", "a"]), profilAdversaire: group(["p", "a"]),
    miroirs: tally(played.filter(mirror).map((p) => byKey.get(p[0]) as TRow)),
  };
}

/** Avancement d'un tournoi pour l'écran, d'après les résumés des tâches (`tournamentTask`) et les combats rangés. */
export function tournamentProgress(
  taches: { etat?: string | null; nonJoues?: number; vcpuS?: number; memMo?: number; horloge?: number }[], rows: TRow[], attendus: number,
) {
  const ok = rows.filter((r) => r[1] !== null && r[5] === 0);
  const ms = ok.map((r) => r[4]).filter((x): x is number => x !== null);
  const sum = (f: (t: (typeof taches)[number]) => number | undefined) => taches.reduce((s, t) => s + (f(t) ?? 0), 0);
  return {
    attendus, rendus: ok.length, echecsMoteur: rows.filter((r) => r[5] === 1).length, nonJoues: sum((t) => t.nonJoues),
    tachesCloses: taches.filter((t) => t.etat === "fini" || t.etat === "echec").length, taches: taches.length,
    vcpuSecondes: sum((t) => t.vcpuS), memoireMaxMo: Math.max(0, ...taches.map((t) => t.memMo ?? 0)) || null,
    coupuresHorloge: sum((t) => t.horloge), dureeCombatMs: { mediane: median(ms), max: ms.length ? Math.max(...ms) : null, n: ms.length },
  };
}

/** Builds par défaut : niveau 100, même capital pour tous (répartition de Kassbi au niveau 101), 7 cœurs comme lui avec ses composants. */
const BASE = { level: 100, tp: 10, mp: 5, agility: 0, science: 0, frequency: 100, cores: 7, ram: 6 };
export const DEFAULT_BUILDS: TBuild[] = [
  { nom: "Force", ...BASE, life: 1300, strength: 320, wisdom: 80, resistance: 0, magic: 0, weapons: [45, 277, 60], chips: [8, 6, 73, 30, 10, 144] },
  { nom: "Magie", ...BASE, life: 1300, strength: 0, wisdom: 80, resistance: 0, magic: 320, weapons: [46, 39, 60], chips: [97, 73, 10, 144, 20, 4] },
  { nom: "Soin", ...BASE, life: 1140, strength: 200, wisdom: 300, resistance: 0, magic: 0, weapons: [45, 277, 60], chips: [10, 4, 11, 3, 8, 6] },
  { nom: "Tank", ...BASE, life: 1140, strength: 200, wisdom: 0, resistance: 300, magic: 0, weapons: [45, 277, 60], chips: [22, 20, 21, 23, 8, 10] },
];
const DEFAULT_PROFILES = ["Equilibre", "Fonceur", "Offensif", "Prudent", "Soigneur"];
const DEFAULT_OPPONENTS = [["Force", "Equilibre"], ["Magie", "Equilibre"], ["Soin", "Soigneur"], ["Tank", "Prudent"]];
export const DEFAULT_SEEDS = 6;

/** Configuration par défaut d'après les profils des robots de test du dépôt (`presets`) ; les adversaires dont le profil manque sont laissés. */
export function defaultConfig(presets: TProfile[]): TConfig {
  const chosen = presets.filter((p) => DEFAULT_PROFILES.includes(p.nom));
  const profils = chosen.length ? chosen : presets.slice(0, 5);
  const names = new Set(profils.map((p) => p.nom));
  const adversaires = DEFAULT_OPPONENTS.filter(([, p]) => names.has(p)).map(([build, profil]) => ({ build, profil }));
  return {
    graines: DEFAULT_SEEDS, builds: DEFAULT_BUILDS, profils,
    adversaires: adversaires.length || !profils.length ? adversaires : [{ build: DEFAULT_BUILDS[0].nom, profil: profils[0].nom }],
  };
}

/**
 * Réglages tout prêts proposés par l'écran, en plus de ceux par défaut. « PT de Kassbi » (demande du 2026-12-12 : nos poireaux
 * jouent à 10 PT quand leurs adversaires en ont 12 à 14) : son build d'avant le restat du 2026-12-12 (A), son build réel depuis (R, 14 PT, hors comparaison de capital) et trois builds à 13 ou 15 PT payés par la vie ou la
 * force, à capital égal plus ses 15 points libres (un PT acheté coûte 30, 35, 40, 45, 50), valeurs totales avec ses composants, son profil ; contre son
 * ancien build et contre le build Soin au profil Soigneur. Build E : mage après une potion de restat (magie 300, 12 PT,
 * Lance-flammes, Double gun, Venin), même capital acheté. Laissé de côté si le profil de Kassbi ou Soigneur manque au dépôt.
 */
export function readyConfigs(presets: TProfile[]): { nom: string; detail: string; config: TConfig }[] {
  const kassbi = presets.find((p) => p.nom === "Kassbi"), healer = presets.find((p) => p.nom === "Soigneur");
  if (!kassbi || !healer) return [];
  const base = {
    level: 102, mp: 6, agility: 60, wisdom: 120, resistance: -30, science: 0, magic: 0, frequency: 140, cores: 7, ram: 6,
    weapons: [45, 277, 60], chips: [8, 6, 73, 30, 10, 144],
  };
  const soin = DEFAULT_BUILDS.find((b) => b.nom === "Soin") as TBuild;
  const ancien = { nom: "A ancien 10 PT", ...base, tp: 10, strength: 330, life: 1403 };
  // Kassbi après son restat du 2026-12-12 (lu sur le site, valeurs totales) : 14 PT payés en vie, Destroyer à la place du Magnum.
  const reel = { nom: "R réel 14 PT", ...base, level: 103, tp: 14, strength: 330, life: 1066, cores: 5, weapons: [277, 40, 60] };
  const typed = ["Equilibre", "Fonceur", "Offensif", "Prudent", "Soigneur"].map((n) => presets.find((p) => p.nom === n));
  const magie = DEFAULT_BUILDS.find((b) => b.nom === "Magie") as TBuild;
  // Force contre mage : le build réel de Kassbi sous six profils, contre le seul archétype mage (10 % au premier tournoi).
  const mage = typed.every((p) => p) ? [{
    nom: "Force contre mage",
    detail: "Le build réel de Kassbi (14 PT) sous six profils (les cinq typés et le sien) contre un mage, 30 graines",
    config: {
      graines: 30,
      builds: [reel, { ...magie, seul: true }],
      profils: [...(typed as TProfile[]).map((p) => ({ nom: p.nom, poids: p.poids })), { nom: "Kassbi", poids: kassbi.poids }],
      adversaires: [{ build: "Magie", profil: "Equilibre" }],
    },
  }] : [];
  return [{
    nom: "PT de Kassbi",
    detail: "Son build réel à 14 PT, l'ancien à 10 PT, des variantes à 13 et 15 PT et un mage, contre l'ancien build et contre un soigneur",
    config: {
      graines: 15,
      builds: [
        ancien,
        reel,
        { nom: "B 13 PT par la vie", ...base, tp: 13, strength: 330, life: 1043 },
        { nom: "C 13 PT par la force", ...base, tp: 13, strength: 240, life: 1403 },
        { nom: "D 15 PT mixte", ...base, tp: 15, strength: 255, life: 963 },
        // Mage après une potion : magie 300 achetée, force à 0 (20 par les composants), 12 PT, vie et sagesse réduites.
        { nom: "E Mage 12 PT", ...base, tp: 12, strength: 20, magic: 300, wisdom: 140, life: 1203, weapons: [46, 39, 60], chips: [97, 10, 4, 11, 144, 73] },
        { ...soin, seul: true },
      ],
      profils: [{ nom: "Kassbi", poids: kassbi.poids }, { nom: "Soigneur", seul: true, poids: healer.poids }],
      adversaires: [{ build: "A ancien 10 PT", profil: "Kassbi" }, { build: "Soin", profil: "Soigneur" }],
    },
  }, ...mage];
}
