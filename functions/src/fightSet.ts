import { getFirestore } from "firebase-admin/firestore";
import { unpack } from "./rawStore";

/**
 * Combats retenus pour une analyse et leur décompte, en un seul endroit : sélection (`selectFights`), sorte d'un combat
 * (`kindOf`), victoires/nuls/défaites et écart au talent (`tally`). Lus par l'analyse des combats, la revue, l'évolution des
 * versions, les recommandations et les questions sur les statistiques. Fonctions pures testées par `test/fightSet.test.js`,
 * cas partagés avec l'app dans `test/fixtures/tally-cases.json`.
 */

export type FightKind = "solo" | "farmer" | "team";
export const FIGHT_KINDS: readonly FightKind[] = ["solo", "farmer", "team"];

/** Sorte d'un combat d'après son type Leek Wars : 0 solo, 1 fermier, 2 équipe ; null sinon (battle royale : 3). */
export function kindOf(f: { type?: unknown } | null | undefined): FightKind | null {
  const t = f?.type;
  return t === 0 ? "solo" : t === 1 ? "farmer" : t === 2 ? "team" : null;
}

const BATTLE_ROYALE = 3;
/** Contextes Leek Wars hors statistiques : 0 test, 1 défi (talent inchangé, adversaire choisi, rejeux en défi compris). */
const TEST_CONTEXT = 0;
const CHALLENGE_CONTEXT = 1;
/** Type Leek Wars de chaque sorte (inverse de `kindOf`), pour filtrer dans la requête. */
const KIND_TYPE: Record<FightKind, number> = { solo: 0, farmer: 1, team: 2 };

/**
 * Clé de version d'IA d'un combat : le numéro de logique (`v46` : 46, 46.1, 46.2… ensemble, un build ne change que profils ou
 * répliques), sinon le commit publié (avant la numérotation), ou « inconnue ».
 */
export const versionKey = (v: any): string =>
  Number.isInteger(v?.number) ? `v${v.number}` : typeof v?.commit === "string" ? v.commit : "inconnue";

export type FightFilter = {
  /** Combats d'un poireau (`usNames`), ou à défaut d'un compte (`farmerId`). */
  leekName?: string;
  farmerId?: number;
  /** Absent : toutes les sortes. */
  kind?: FightKind;
  /** Commit de la version d'IA (`versionKey`), « inconnue » pour les combats sans version. */
  versionCommit?: string;
  /** Date minimale du combat, en secondes. */
  since?: number;
  /** Combats rendus au plus, les plus récents. */
  limit?: number;
  /** Combats lus au plus dans Firestore avant filtrage (500 par défaut). */
  scan?: number;
  /** Combats de test (contexte 0) gardés. Exclus par défaut. */
  withTests?: boolean;
  /** Défis (contexte 1) gardés. Exclus par défaut : ils ne comptent pas comme des combats classés. */
  withChallenges?: boolean;
  /** Battle royales exclues. */
  withoutBattleRoyale?: boolean;
  /** Combats contre l'un de ces poireaux exclus (nos propres poireaux, pour l'évolution des versions). */
  notAgainst?: string[];
};

/** Raisons d'écart qui sont des exclusions (comptées dans `excluded`), par opposition au périmètre demandé. */
const EXCLUSIONS = new Set(["test", "challenge", "battle-royale", "against-own"]);

/** Raison pour laquelle un combat (données du document `fights/{id}`) n'est pas retenu, ou null s'il l'est. */
export function rejectReason(f: any, o: FightFilter): string | null {
  if (f?.status !== "done") return "not-done";
  if (!o.withTests && f.context === TEST_CONTEXT) return "test";
  if (!o.withChallenges && f.context === CHALLENGE_CONTEXT) return "challenge";
  if (o.withoutBattleRoyale && f.type === BATTLE_ROYALE) return "battle-royale";
  if (o.notAgainst?.length) {
    const ours = new Set(o.notAgainst);
    if ((f.them ?? []).some((l: any) => ours.has(String(l?.name)))) return "against-own";
  }
  if (o.kind && kindOf(f) !== o.kind) return "kind";
  if (o.versionCommit && versionKey(f.aiVersion) !== o.versionCommit) return "version";
  if (o.since != null && !(Number(f.date) >= o.since)) return "since";
  return null;
}

/** Combats lus par défaut avant filtrage. */
const SCAN = 500;

/**
 * Combats terminés de l'appelant, du plus récent au plus ancien, retenus par `o`. Une seule requête Firestore (poireau ou
 * compte, sorte, date ; index dans `firestore.indexes.json`), le reste filtré ici par `rejectReason` : la version l'est
 * après la limite de lecture. `excluded` : combats écartés par une exclusion (test, défi, battle royale, contre un de nos
 * poireaux) ; `scanned` : documents lus, `scanFull` : la limite de lecture est atteinte (échantillon peut-être tronqué).
 */
export async function selectFights(uid: string, o: FightFilter) {
  let q: FirebaseFirestore.Query = getFirestore().collection("fights").where("ownerUid", "==", uid);
  if (o.leekName) q = q.where("usNames", "array-contains", o.leekName);
  else if (Number.isInteger(o.farmerId)) q = q.where("farmerId", "==", o.farmerId);
  else throw new Error("selectFights : poireau ou compte requis");
  // Sorte filtrée avant la limite de lecture : sinon 500 combats solo récents masqueraient tous les combats fermier.
  if (o.kind) q = q.where("type", "==", KIND_TYPE[o.kind]);
  if (o.since != null) q = q.where("date", ">=", o.since);
  const scan = o.scan ?? SCAN;
  const snap = await q.orderBy("date", "desc").limit(scan).get();
  let excluded = 0;
  const fights = snap.docs.filter((d) => {
    const why = rejectReason(d.data(), o);
    if (why && EXCLUSIONS.has(why)) excluded++;
    return why == null;
  });
  return { fights: o.limit != null ? fights.slice(0, o.limit) : fights, excluded, scanned: snap.size, scanFull: snap.size >= scan };
}

/**
 * Talent des fermiers avant un combat fermier (`report.farmer1`/`farmer2` d'un combat classé ; absent en défi), vu depuis
 * notre camp `our`. Null quand il manque.
 */
export function farmerTalentsOf(f: any, our: 1 | 2 | null): { usFarmerTalent: number | null; themFarmerTalent: number | null } {
  const talent = (n: number) => {
    const t = f?.report?.[`farmer${n}`]?.talent;
    return typeof t === "number" && Number.isFinite(t) ? t : null;
  };
  if (our == null) return { usFarmerTalent: null, themFarmerTalent: null };
  return { usFarmerTalent: talent(our), themFarmerTalent: talent(our === 1 ? 2 : 1) };
}

/** Notre camp dans le détail d'un combat, retrouvé par les poireaux de notre résumé (`us`). */
export function ourSide(f: any, us: { id?: unknown }[] | undefined): 1 | 2 | null {
  const ids = new Set((us ?? []).map((l) => Number(l?.id)));
  const has = (n: number) => (f?.[`leeks${n}`] ?? []).some((l: any) => ids.has(Number(l?.id)));
  return has(1) ? 1 : has(2) ? 2 : null;
}

/**
 * Données des combats `docs`, talents des fermiers compris. Un combat fermier rangé avant ces champs les reçoit ici, tirés
 * du détail rangé (`fightRaw`), et les garde (null s'ils manquent au détail) : remplissage au fil de l'eau, sans migration.
 * Un détail illisible est journalisé, le combat reste sans talent de fermier.
 */
export async function withFarmerTalents(docs: FirebaseFirestore.QueryDocumentSnapshot[]): Promise<any[]> {
  const rows = docs.map((d) => d.data());
  const todo = docs.map((d, i) => ({ d, i })).filter(({ i }) => kindOf(rows[i]) === "farmer" && rows[i].usFarmerTalent === undefined);
  const db = getFirestore();
  for (let k = 0; k < todo.length; k += 50) {
    const chunk = todo.slice(k, k + 50);
    const raws = await db.getAll(...chunk.map(({ d }) => db.doc(`fightRaw/${d.id}`)), { fieldMask: ["fight"] });
    const batch = db.batch();
    let writes = 0;
    for (const [j, { d, i }] of chunk.entries()) {
      const packed = raws[j].get("fight");
      if (!packed) continue; // détail pas rangé : redemandé à la prochaine lecture
      try {
        const f = unpack(packed);
        const t = farmerTalentsOf(f, ourSide(f, rows[i].us));
        Object.assign(rows[i], t);
        batch.update(d.ref, t);
        writes++;
      } catch (e: any) {
        console.error(`Combat ${d.id} : talents des fermiers illisibles`, e?.message ?? e);
      }
    }
    if (writes) {
      await batch.commit().catch((e: any) => console.error("Talents des fermiers non rangés", e?.message ?? e));
    }
  }
  return rows;
}

type Side = { talent?: number | null }[] | undefined | null;

/** Combat compté par `tally` : résultat de notre point de vue, type, talents avant le combat. */
export type TallyFight = {
  type?: unknown; result?: string | null; us?: Side; them?: Side;
  usFarmerTalent?: number | null; themFarmerTalent?: number | null;
};

const mean = (s: Side) => {
  const t = (s ?? []).map((l) => l?.talent).filter((x): x is number => typeof x === "number" && Number.isFinite(x));
  return t.length ? t.reduce((a, b) => a + b, 0) / t.length : null;
};
const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v);

/**
 * Talents des deux camps avant le combat : ceux des fermiers pour un combat fermier, sinon la moyenne des talents des
 * poireaux de chaque camp (solo, équipe). Null si l'un manque.
 */
export function talentsOf(f: TallyFight): { us: number; them: number } | null {
  if (kindOf(f) === "farmer") {
    return isNum(f.usFarmerTalent) && isNum(f.themFarmerTalent) ? { us: f.usFarmerTalent, them: f.themFarmerTalent } : null;
  }
  const us = mean(f.us), them = mean(f.them);
  return us == null || them == null ? null : { us, them };
}

/** Score attendu de notre camp (formule Elo, 400 points). */
export const expectedScore = (us: number, them: number) => 1 / (1 + 10 ** ((them - us) / 400));

export type Tally = {
  /** Combats au résultat connu : wins + draws + losses. */
  n: number; wins: number; draws: number; losses: number;
  /** Combats au résultat inconnu (camp non identifié) : hors de tout le reste. */
  unknown: number;
  /** Combats au résultat connu dont les deux talents sont connus : seuls comptés dans score, expected et variance. */
  rated: number;
  /** Somme des scores (victoire 1, nul ½), somme des scores attendus, somme des variances e(1−e). Sans arrondi. */
  score: number; expected: number; variance: number;
};

/** Victoires, nuls, défaites et écart au talent d'une série de combats : l'unique décompte du serveur. */
export function tally(fights: TallyFight[]): Tally {
  const t: Tally = { n: 0, wins: 0, draws: 0, losses: 0, unknown: 0, rated: 0, score: 0, expected: 0, variance: 0 };
  for (const f of fights) {
    const s = f.result === "win" ? 1 : f.result === "draw" ? 0.5 : f.result === "loss" ? 0 : null;
    if (s == null) {
      t.unknown++;
      continue;
    }
    t.n++;
    if (s === 1) t.wins++;
    else if (s === 0) t.losses++;
    else t.draws++;
    const talents = talentsOf(f);
    if (!talents) continue;
    const e = expectedScore(talents.us, talents.them);
    t.rated++;
    t.score += s;
    t.expected += e;
    t.variance += e * (1 - e);
  }
  return t;
}
