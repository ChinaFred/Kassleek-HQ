import { cutCounts } from "./cuts";
import { reportSummary } from "./fightReport";
import { expectedScore, talentsOf, versionKey } from "./fightSet";

/**
 * Totaux de l'écran Statistiques, calculés par le serveur : un document par éleveur et par jour civil (heure de Paris),
 * `statsJours/{uid}_{jour}`, recalculé en entier à partir des combats du jour (`statsDaysStore.ts`). Les combats y sont
 * rangés par groupe (sorte × version × composition) : un combat fermier ou équipe contient plusieurs de nos poireaux, et
 * les cartes le comptent une seule fois. Tous les combats d'un groupe contiennent tous les poireaux de sa composition :
 * le filtre poireau garde les groupes dont la composition le contient, le filtre compte ceux dont la composition croise
 * ses poireaux. Chaque groupe porte ce que les calculs de l'app (`lib/features/stats/stats.dart`) lisent, sommé ou gardé
 * tel quel (premier combat, dernière valeur, liste des combats) : l'app refait chaque carte à l'identique.
 * Fonctions pures testées par `test/statsDays.test.js`, fixtures `stats-fights.json` et `stats-days.json`.
 */

/**
 * Version du schéma des documents du jour : un changement relance la reprise complète (`refreshStats`). Même valeur dans
 * l'app ; `test/fixtures/stats-days.json` la porte.
 */
export const SCHEMA = 1;

/** Fuseau des jours civils. */
export const TIME_ZONE = "Europe/Paris";

/** Champs d'un combat lus par `dayAggregate` et `relevantView` (`select` des lectures de `statsDaysStore.ts`). */
export const FIGHT_FIELDS = [
  "id", "date", "type", "context", "status", "ownerUid", "result", "usFarmerTalent", "themFarmerTalent",
  "fightReportUnavailable", "us", "them", "aiVersion", "indicators", "fightReport",
];

/** Types Leek Wars de l'écran : solo, fermier, équipe (battle royale exclue). */
const TYPES = new Set([0, 1, 2]);

const isObj = (v: unknown): v is Record<string, any> => typeof v === "object" && v !== null && !Array.isArray(v);
const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);
const list = (v: unknown): any[] => (Array.isArray(v) ? v : []);

/**
 * Combat compté dans les statistiques : terminé, ni test (contexte 0) ni défi (contexte 1), solo, fermier ou équipe, daté.
 * Même règle que la lecture de l'écran (`status == done`, `compteEnStats`, types de `filtrer`).
 */
export function counts(f: any): boolean {
  return isObj(f) && f.status === "done" && f.context !== 0 && f.context !== 1 && TYPES.has(f.type) && isNum(f.date);
}

const PARIS = new Intl.DateTimeFormat("en-CA", {
  timeZone: TIME_ZONE, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit",
  hourCycle: "h23",
});

/** Date et heure de Paris d'un instant (ms). */
function parisParts(ms: number) {
  const p: Record<string, string> = {};
  for (const x of PARIS.formatToParts(new Date(ms))) p[x.type] = x.value;
  return p;
}

/** Jour civil de Paris (`2026-12-10`) d'une date de combat en secondes Unix. */
export function dayKey(date: number): string {
  const p = parisParts(date * 1000);
  return `${p.year}-${p.month}-${p.day}`;
}

/**
 * Premier jour d'une période de `days` jours à l'instant `now` (ms) : aujourd'hui à Paris et les `days` jours civils pleins
 * qui précèdent (« 30 jours » : 31 documents du jour). Même règle que `premierJour` (app).
 */
export function firstDay(now: number, days: number): string {
  const [y, m, d] = dayKey(now / 1000).split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d - days)).toISOString().slice(0, 10);
}

/** Règle de période des statistiques, dite à Claude avec le libellé « N jours ». */
export const PERIOD_RULE = "jours civils, heure de Paris, aujourd'hui compris";

/** Jour valide au format `AAAA-MM-JJ`. */
export function isDayKey(v: unknown): v is string {
  if (typeof v !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(v)) return false;
  const [y, m, d] = v.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d)).toISOString().slice(0, 10) === v;
}

/** Décalage de Paris sur l'UTC à l'instant `ms`, en ms. */
function parisOffset(ms: number): number {
  const p = parisParts(ms);
  return Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute, +p.second) - Math.floor(ms / 1000) * 1000;
}

/**
 * Bornes d'un jour de Paris en secondes Unix : `debut` (minuit) compris, `fin` (minuit suivant) exclu. Les changements
 * d'heure ont lieu à 1 h UTC : le décalage pris 2 h avant minuit UTC est celui de minuit à Paris.
 */
export function dayBounds(jour: string): { debut: number; fin: number } {
  const [y, m, d] = jour.split("-").map(Number);
  const midnight = (utc: number) => (utc - parisOffset(utc - 7_200_000)) / 1000;
  return { debut: midnight(Date.UTC(y, m - 1, d)), fin: midnight(Date.UTC(y, m - 1, d + 1)) };
}

/** Garde les clés présentes (ni absentes ni `undefined`) de `m`. */
function pick(m: unknown, keys: string[]): Record<string, unknown> {
  const o: Record<string, unknown> = {};
  if (!isObj(m)) return o;
  for (const k of keys) if (m[k] !== undefined) o[k] = m[k];
  return o;
}

/**
 * Champs d'un combat qui comptent pour les statistiques, ou null si le combat ne compte pas (`counts`). Le déclencheur
 * compare la vue avant et après une écriture : seul un changement de vue marque le jour à recalculer. Tout champ lu par
 * `dayAggregate` y figure : `test/statsDays.test.js` vérifie que la vue donne les mêmes totaux que le combat entier.
 */
export function relevantView(f: any): Record<string, unknown> | null {
  if (!counts(f)) return null;
  const objs = (l: unknown, keys: string[]) => list(l).filter(isObj).map((x) => pick(x, keys));
  const v: Record<string, unknown> = pick(f, [
    "id", "date", "type", "context", "status", "ownerUid", "result", "usFarmerTalent", "themFarmerTalent",
  ]);
  // Date de la marque (Timestamp) : seule sa présence compte.
  if (f.fightReportUnavailable != null) v.fightReportUnavailable = true;
  if (Array.isArray(f.us)) {
    v.us = f.us.filter(isObj).map((x: Record<string, any>) => {
      const o = pick(x, ["name", "talent", "level"]);
      if (x.equipment !== undefined) o.equipment = isObj(x.equipment) ? pick(x.equipment, ["weapons", "chips"]) : x.equipment;
      return o;
    });
  }
  if (Array.isArray(f.them)) v.them = objs(f.them, ["talent"]);
  if (isObj(f.aiVersion)) v.aiVersion = pick(f.aiVersion, ["commit", "number"]);
  if (isObj(f.indicators)) {
    const ind = f.indicators;
    v.indicators = {
      ...pick(ind, ["turns", "turnLimit", "enemyLifePct"]),
      ...(Array.isArray(ind.leeks) ? { leeks: objs(ind.leeks, ["name", "deathTurn", "tpUnder", "turns", "uses"]) } : {}),
    };
  }
  // Résumé du rapport (identique pour un rapport complet pas encore compacté) : version, coupures, PT par poireau.
  if (isObj(f.fightReport)) v.fightReport = reportSummary(f.fightReport);
  return v;
}

/** Texte d'une valeur JSON aux clés triées : deux vues égales donnent le même texte. */
export function canonical(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(canonical).join(",")}]`;
  if (isObj(v)) {
    return `{${Object.keys(v).filter((k) => v[k] !== undefined).sort().map((k) => `${JSON.stringify(k)}:${canonical(v[k])}`).join(",")}}`;
  }
  return JSON.stringify(v ?? null);
}

/**
 * Jours à recalculer après l'écriture d'un combat (`before`, `after` : données avant et après, null si absentes) : rien si
 * la vue utile n'a pas changé ; sinon le jour de l'ancienne et de la nouvelle vue, pour leur propriétaire.
 */
export function daysToMark(before: any, after: any): { uid: string; jour: string }[] {
  const a = relevantView(before), b = relevantView(after);
  if (canonical(a) === canonical(b)) return [];
  const out = new Map<string, { uid: string; jour: string }>();
  for (const v of [a, b]) {
    if (!v || typeof v.ownerUid !== "string" || !v.ownerUid) continue;
    const d = { uid: v.ownerUid, jour: dayKey(v.date as number) };
    out.set(`${d.uid}_${d.jour}`, d);
  }
  return [...out.values()];
}

/** Score réel : victoire 1, nul ½, défaite 0 ; null pour un résultat inconnu. */
const scoreOf = (r: unknown) => (r === "win" ? 1 : r === "draw" ? 0.5 : r === "loss" ? 0 : null);

/** Tranche d'un écart de talent (nous − eux), comme `trancheDe` (app) : ≤ -200, -200 à -100, … ≥ +200. */
export function trancheOf(gap: number): number {
  if (gap <= -200) return 0;
  if (gap <= -100) return 1;
  if (gap < -50) return 2;
  if (gap <= 50) return 3;
  if (gap < 100) return 4;
  if (gap < 200) return 5;
  return 6;
}
const TRANCHES = 7;

/** Noms de nos poireaux (`us`), comme `nomsDe`. */
const namesOf = (f: any): string[] => list(f.us).filter((x) => isObj(x) && typeof x.name === "string").map((x) => x.name);
/** Id du combat (champ `id`), ou null s'il n'est pas entier. */
const idOf = (f: any): number | null => (Number.isInteger(f.id) ? f.id : null);
/** Tour de mort du premier de nos poireaux mort, comme `premiereMort`. */
function firstDeath(ind: any): number | null {
  const t = list(ind?.leeks).map((l) => l?.deathTurn).filter(isNum).map(Math.trunc);
  return t.length ? Math.min(...t) : null;
}

/** Version d'IA gardée pour le libellé : commit et numéro, seulement. */
const versionLabel = (v: unknown) => (isObj(v) ? pick(v, ["commit", "number"]) : null);

export type Waste = { tours: number; toursSous: number; ecourtees: number; jeu: number; nonDistinguees: number };
/** Dernière valeur d'un poireau (talent ou niveau) : date et id du combat, valeur, combats où elle est connue. */
export type LastValue = { t: number; id: number | null; v: number; n: number };

export type LeekDay = {
  nom: string;
  talent: LastValue | null;
  niveau: LastValue | null;
  /** Tours sous les PT max et coupures du poireau et de ses bulbes. */
  gaspillage: Waste;
  /**
   * Usage de l'équipement : combats avec ses indicateurs, tours joués ; par item (clé du catalogue), usages et tours des
   * combats où il était équipé ou utilisé ; équipement du dernier combat qui en porte un.
   */
  usage: {
    combats: number; tours: number; items: { cle: string; u: number; t: number }[];
    dernier: { t: number; id: number | null; cles: string[] } | null;
  };
  /** PT relevés par le rapport du combat (`tp`) : tours et PT non dépensés, poireau seul, sans ses bulbes. */
  rapports: { tpTours: number; tpPerdus: number };
};

export type DayGroup = {
  /** Type Leek Wars (0 solo, 1 fermier, 2 équipe), version (commit ou « inconnue »), noms triés de nos poireaux (`us`). */
  type: number; version: string; compo: string[];
  /** Premier combat du groupe (date, id) et sa version d'IA (`commit`, `number`) : libellés et ordre des versions. */
  premier: number; premierId: number | null; aiVersion: Record<string, unknown> | null;
  n: number;
  /** Décompte de `Agg` (app) et `tally` (serveur), sans arrondi. */
  agg: { wins: number; draws: number; losses: number; unknown: number; rated: number; score: number; expected: number; variance: number };
  /** Carte 4 : par tranche d'écart de talent, combats au résultat connu, scores réel et attendu sommés. */
  tranches: { n: number[]; score: number[]; attendu: number[] };
  /** Carte 5. */
  defaites: { total: number; mortTot: number; mortTard: number; limiteLoin: number; limitePresque: number; sansIndicateurs: number };
  /** Carte 6, tous nos poireaux du combat (coéquipiers compris) : `analyses`, combats dont le journal est analysé. */
  gaspillage: Waste & { analyses: number };
  /**
   * Combats du groupe par date puis id (tableaux parallèles) : id, date, écart (score réel − attendu) × 100 ou null
   * (talents ou résultat inconnus), rapport (-1 : journal indisponible sur Leek Wars ; 0 : sans rapport ; sinon sa version).
   */
  combats: { id: (number | null)[]; t: number[]; ecart: (number | null)[]; rapport: number[] };
  /** Un par poireau de la composition, dans le même ordre. */
  poireaux: LeekDay[];
};

export type DayAggregate = { combats: number; groupes: DayGroup[] };

const zeroWaste = (): Waste => ({ tours: 0, toursSous: 0, ecourtees: 0, jeu: 0, nonDistinguees: 0 });

/** Tours sous les PT max (indicateurs) et coupures (rapport) d'un combat, pour un poireau ou tous. Comme `gaspillageParVersion`. */
function addWaste(w: Waste, f: any, leek: string | null): boolean {
  const ind = f.indicators;
  for (const l of list(ind?.leeks)) {
    if (!isObj(l) || (leek != null && l.name !== leek)) continue;
    const under = l.tpUnder;
    const turns = l.turns ?? ind?.turns;
    if (!isNum(under) || !isNum(turns) || !(turns > 0)) continue;
    w.tours += Math.trunc(turns);
    w.toursSous += Math.trunc(under);
  }
  const c = isObj(f.fightReport) ? cutCounts(f.fightReport, leek) : null;
  if (!c) return false;
  w.ecourtees += c.ecourtees;
  w.jeu += c.jeu;
  w.nonDistinguees += c.nonDistinguees;
  return true;
}

function newLeek(nom: string): LeekDay {
  return {
    nom, talent: null, niveau: null, gaspillage: zeroWaste(), usage: { combats: 0, tours: 0, items: [], dernier: null },
    rapports: { tpTours: 0, tpPerdus: 0 },
  };
}

/** Ajoute un combat (date et id croissants) au poireau `p`. */
function addLeekFight(p: LeekDay, f: any, items: Map<string, { cle: string; u: number; t: number }>) {
  const t = f.date as number;
  const id = idOf(f);
  const us = list(f.us).find((x) => isObj(x) && x.name === p.nom);
  const last = (old: LastValue | null, v: unknown): LastValue | null =>
    isNum(v) ? { t, id, v, n: (old?.n ?? 0) + 1 } : old;
  p.talent = last(p.talent, us?.talent);
  p.niveau = last(p.niveau, us?.level);
  addWaste(p.gaspillage, f, p.nom);
  // Carte 7, comme `usageEquipement` : combats où le poireau a ses indicateurs.
  const l = list(f.indicators?.leeks).find((x) => isObj(x) && x.name === p.nom);
  const turns = l?.turns ?? f.indicators?.turns;
  if (l && isNum(turns)) {
    const n = Math.trunc(turns);
    p.usage.combats++;
    p.usage.tours += n;
    const eq = isObj(us?.equipment) ? us.equipment : null;
    const worn = eq ? [...new Set([...list(eq.weapons).map((w) => `weapon_${w}`), ...list(eq.chips).map((c) => `chip_${c}`)])] : [];
    if (worn.length) p.usage.dernier = { t, id, cles: worn };
    const uses: Record<string, unknown> = isObj(l.uses) ? l.uses : {};
    for (const k of new Set([...worn, ...Object.keys(uses)])) {
      let it = items.get(k);
      if (!it) items.set(k, (it = { cle: k, u: 0, t: 0 }));
      it.t += n;
      const u = uses[k];
      it.u += isNum(u) ? Math.trunc(u) : 0;
    }
  }
  if (isObj(f.fightReport)) {
    const tp = reportSummary(f.fightReport).tp.find((e) => e.who === p.nom);
    p.rapports.tpTours += tp?.turns ?? 0;
    p.rapports.tpPerdus += tp?.tpLost ?? 0;
  }
}

/**
 * Agrégats d'un jour à partir de ses combats (ceux qui ne comptent pas sont ignorés) : `combats`, nombre de combats
 * comptés, égal à la somme des `n` ; un groupe par sorte × version × composition, dans l'ordre de leur premier combat.
 * Combats parcourus par date puis id : à date égale, l'id départage, ici comme dans l'app.
 */
export function dayAggregate(fights: any[]): DayAggregate {
  const rows = fights.filter(counts).sort((a, b) => a.date - b.date || (idOf(a) ?? 0) - (idOf(b) ?? 0));
  const groups = new Map<string, { g: DayGroup; items: Map<string, { cle: string; u: number; t: number }>[] }>();
  for (const f of rows) {
    const compo = [...new Set(namesOf(f))].sort();
    const version = versionKey(f.aiVersion);
    const key = JSON.stringify([f.type, version, compo]);
    let e = groups.get(key);
    if (!e) {
      e = {
        g: {
          type: f.type, version, compo, premier: f.date, premierId: idOf(f), aiVersion: versionLabel(f.aiVersion), n: 0,
          agg: { wins: 0, draws: 0, losses: 0, unknown: 0, rated: 0, score: 0, expected: 0, variance: 0 },
          tranches: { n: Array(TRANCHES).fill(0), score: Array(TRANCHES).fill(0), attendu: Array(TRANCHES).fill(0) },
          defaites: { total: 0, mortTot: 0, mortTard: 0, limiteLoin: 0, limitePresque: 0, sansIndicateurs: 0 },
          gaspillage: { ...zeroWaste(), analyses: 0 },
          combats: { id: [], t: [], ecart: [], rapport: [] },
          poireaux: compo.map(newLeek),
        },
        items: compo.map(() => new Map()),
      };
      groups.set(key, e);
    }
    const g = e.g;
    g.n++;
    const s = scoreOf(f.result);
    const talents = talentsOf(f);
    const expected = talents ? expectedScore(talents.us, talents.them) : null;
    // Cartes 3 (`Agg` par version) et 4 (tranches : talents connus, donc `rated` = combats au résultat connu).
    if (s == null) g.agg.unknown++;
    else {
      if (s === 1) g.agg.wins++;
      else if (s === 0) g.agg.losses++;
      else g.agg.draws++;
      if (expected != null) {
        g.agg.rated++;
        g.agg.score += s;
        g.agg.expected += expected;
        g.agg.variance += expected * (1 - expected);
        const i = trancheOf(talents!.us - talents!.them);
        g.tranches.n[i]++;
        g.tranches.score[i] += s;
        g.tranches.attendu[i] += expected;
      }
    }
    // Carte 5, comme `partsDefaites`.
    if (f.result === "loss") {
      const d = g.defaites;
      d.total++;
      const ind = isObj(f.indicators) ? f.indicators : null;
      const enemy = ind?.enemyLifePct;
      const death = firstDeath(ind);
      if (ind?.turnLimit === true && isNum(enemy)) {
        if (enemy >= 50) d.limiteLoin++;
        else d.limitePresque++;
      } else if (ind?.turnLimit !== true && death != null) {
        if (death <= 5) d.mortTot++;
        else d.mortTard++;
      } else d.sansIndicateurs++;
    }
    if (addWaste(g.gaspillage, f, null)) g.gaspillage.analyses++;
    // Carte 1 (écart glissant) et journaux à analyser.
    g.combats.id.push(idOf(f));
    g.combats.t.push(f.date);
    g.combats.ecart.push(s != null && expected != null ? (s - expected) * 100 : null);
    const rv = f.fightReport?.version;
    g.combats.rapport.push(f.fightReportUnavailable != null ? -1 : isObj(f.fightReport) && isNum(rv) && rv > 0 ? rv : 0);
    g.poireaux.forEach((p, i) => addLeekFight(p, f, e!.items[i]));
  }
  const groupes = [...groups.values()].map(({ g, items }) => {
    // Items par clé : ordre fixe (l'app départage à usage par tour égal par la clé).
    g.poireaux.forEach((p, i) => (p.usage.items = [...items[i].values()].sort((a, b) => (a.cle < b.cle ? -1 : a.cle > b.cle ? 1 : 0))));
    return g;
  });
  return { combats: rows.length, groupes };
}

/**
 * Taille d'un document Firestore en octets, selon la règle publiée (nom du document, champs : nom + 1, texte : UTF-8 + 1,
 * nombre et date : 8, booléen et null : 1, tableau et objet : somme de leurs éléments, document : 32 de plus). Garde-fou
 * avant l'écriture d'un jour (1 Mo au plus par document).
 */
export function docSize(path: string, data: unknown): number {
  const str = (s: string) => Buffer.byteLength(s, "utf8") + 1;
  const val = (v: unknown): number => {
    if (v == null || typeof v === "boolean") return 1;
    if (typeof v === "number") return 8;
    if (typeof v === "string") return str(v);
    if (Array.isArray(v)) return v.reduce((a: number, x) => a + val(x), 0);
    if (isObj(v) && typeof v.toMillis === "function") return 8;
    if (isObj(v)) return Object.entries(v).reduce((a, [k, x]) => a + str(k) + val(x), 0);
    return 8;
  };
  return path.split("/").reduce((a, s) => a + str(s), 16) + val(data) + 32;
}

/** Jours demandés par `refreshStats` (`forcer`) au plus par appel. */
export const MAX_FORCED_DAYS = 40;

/** Jours forcés acceptés : les FORCED_WINDOW_DAYS derniers jours de Paris, jusqu'à demain (horloges décalées). */
export const FORCED_WINDOW_DAYS = 400;

/**
 * `forcer` de `refreshStats` vérifié à l'instant `now` (ms) : liste de jours `AAAA-MM-JJ`, sans doublon, MAX_FORCED_DAYS
 * au plus. `jours` : ceux de la fenêtre (FORCED_WINDOW_DAYS derniers jours) ; `horsFenetre` : les autres, ignorés.
 */
export function checkForced(
  raw: unknown, now: number = Date.now(),
): { ok: true; jours: string[]; horsFenetre: string[] } | { ok: false; error: string } {
  if (raw == null) return { ok: true, jours: [], horsFenetre: [] };
  if (!Array.isArray(raw)) return { ok: false, error: "forcer : liste de jours attendue." };
  if (raw.length > MAX_FORCED_DAYS) return { ok: false, error: `forcer : ${MAX_FORCED_DAYS} jours au plus.` };
  if (!raw.every(isDayKey)) return { ok: false, error: "forcer : jour invalide (AAAA-MM-JJ attendu)." };
  const min = dayKey(now / 1000 - FORCED_WINDOW_DAYS * 86_400);
  const max = dayKey(now / 1000 + 86_400);
  const all = [...new Set(raw as string[])];
  return { ok: true, jours: all.filter((j) => j >= min && j <= max), horsFenetre: all.filter((j) => j < min || j > max) };
}

/** Échecs de suite après lesquels un jour marqué n'est plus repris de lui-même (abandon signalé). */
export const MAX_FAILURES = 4;
/** Attente avant de reprendre un jour marqué après son n-ième échec : RETRY_BASE_MS × 2^(n-1). */
export const RETRY_BASE_MS = 15 * 60_000;

/**
 * État d'un jour marqué d'après ses échecs de suite (`echecs`) et l'heure du dernier essai (`dernierEssai`, ms) :
 * `pret` (à recalculer), `differe` (attente après un échec), `abandon` (MAX_FAILURES échecs). Une nouvelle écriture de
 * combat repose le marqueur sans échec ; un jour forcé est recalculé quel que soit son état.
 */
export function retryState(echecs: unknown, dernierEssai: unknown, now: number): "pret" | "differe" | "abandon" {
  if (!isNum(echecs) || echecs < 1) return "pret";
  if (echecs >= MAX_FAILURES) return "abandon";
  if (!isNum(dernierEssai)) return "pret";
  return now - dernierEssai < RETRY_BASE_MS * 2 ** (Math.trunc(echecs) - 1) ? "differe" : "pret";
}

/**
 * `encore` de `refreshStats` : rappeler tout de suite fera avancer quelque chose. Jours marqués (`reste`) hors jours
 * différés ou abandonnés, ou en échec pendant l'appel (`differes`) ; reprise ni finie ni arrêtée par une erreur.
 */
export function encoreOf(reste: number, differes: number, reprise: "faite" | "en-cours" | "occupee", repriseEnErreur: boolean): boolean {
  return reste - differes > 0 || (reprise !== "faite" && !repriseEnErreur);
}
