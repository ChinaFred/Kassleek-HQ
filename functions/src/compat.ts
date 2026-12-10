import { HttpsError } from "firebase-functions/v2/https";
import { gh, repoOf } from "./github";
import { cached } from "./firestoreCache";

/**
 * Table de compatibilité du dépôt d'IA (`data/compatibilite.json`, branche par défaut) : ce que l'IA exploite de chaque type
 * d'effet, et les objets qu'elle ne lance jamais. Entrée externe : lecture bornée, champs typés, entrée illisible écartée.
 * Absente, illisible ou d'un schéma inconnu : rien n'est bloqué, la compatibilité de chaque objet est « inconnue ».
 * Contrat (schéma 1) : `effets[]` {id (champ `id` d'un effet de l'API), nom, niveau joue|partiel|ignore, detail, voies,
 * nonExploiteSur [{type, id, nom}], passif} ; `objetsExclus[]` {type chip|weapon, id (id d'une puce, `item` d'une arme), nom,
 * raison} ; `notes[]`. Fonctions pures (`parseCompat`, `classify`) testées par `test/compat.test.js`.
 */

export const COMPAT_PATH = "data/compatibilite.json";
const MAX_BYTES = 300_000;
const TTL_MS = 3600 * 1000;
/** Table absente, illisible ou en erreur : gardée peu de temps, l'éleveur peut la corriger. */
const SHORT_TTL_MS = 5 * 60 * 1000;
const MAX_ENTRIES = 500;
const MAX_TEXT = 400;
const LEVELS = ["joue", "partiel", "ignore"] as const;

export type CompatLevel = (typeof LEVELS)[number];
type Ref = { type: "chip" | "weapon"; id: number; nom: string };
export type CompatEffect = { id: number; nom: string; niveau: CompatLevel; detail: string | null; nonExploiteSur: Ref[]; passif: boolean };
export type CompatTable = { schema: 1; effets: CompatEffect[]; objetsExclus: (Ref & { raison: string })[]; notes: string[]; ignorees: number };
export type CompatState = {
  etat: "lue" | "absente" | "illisible" | "schema-inconnu" | "sans-depot";
  detail: string; repo: string | null; table: CompatTable | null;
};

const text = (v: unknown, max = MAX_TEXT) => (typeof v === "string" ? v.slice(0, max) : null);
const int = (v: unknown) => (typeof v === "number" && Number.isSafeInteger(v) && v >= 0 ? v : null);

function ref(v: any): Ref | null {
  const id = int(v?.id);
  if ((v?.type !== "chip" && v?.type !== "weapon") || id == null) return null;
  return { type: v.type, id, nom: text(v?.nom, 100) ?? "" };
}

/** Table validée, ou la raison du refus. Une entrée mal formée est écartée et comptée (`ignorees`), pas devinée. */
export function parseCompat(raw: unknown): { table: CompatTable } | { etat: "illisible" | "schema-inconnu"; detail: string } {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return { etat: "illisible", detail: "objet JSON attendu" };
  const r = raw as any;
  if (r.schema !== 1) return { etat: "schema-inconnu", detail: `schéma ${JSON.stringify(r.schema ?? null).slice(0, 20)} (1 attendu)` };
  if (!Array.isArray(r.effets) || !Array.isArray(r.objetsExclus)) return { etat: "illisible", detail: "effets ou objetsExclus manquants" };
  let ignorees = 0;
  const effets: CompatEffect[] = [];
  for (const e of r.effets.slice(0, MAX_ENTRIES)) {
    const id = int(e?.id);
    if (id == null || !LEVELS.includes(e?.niveau)) {
      ignorees++;
      continue;
    }
    const refs = Array.isArray(e?.nonExploiteSur) ? e.nonExploiteSur.slice(0, MAX_ENTRIES).map(ref) : [];
    ignorees += refs.filter((x: Ref | null) => !x).length;
    effets.push({
      id, nom: text(e?.nom, 100) ?? `effet ${id}`, niveau: e.niveau, detail: text(e?.detail),
      nonExploiteSur: refs.filter((x: Ref | null): x is Ref => !!x), passif: e?.passif === true,
    });
  }
  const objetsExclus: (Ref & { raison: string })[] = [];
  for (const o of r.objetsExclus.slice(0, MAX_ENTRIES)) {
    const x = ref(o);
    if (!x) {
      ignorees++;
      continue;
    }
    objetsExclus.push({ ...x, raison: text(o?.raison) ?? "" });
  }
  const notes = Array.isArray(r.notes) ? r.notes.slice(0, 30).map((n: unknown) => text(n)).filter((n: string | null): n is string => !!n) : [];
  ignorees += Math.max(0, r.effets.length - MAX_ENTRIES) + Math.max(0, r.objetsExclus.length - MAX_ENTRIES);
  return { table: { schema: 1, effets, objetsExclus, notes, ignorees } };
}

export type Classified = {
  /** non-joue : objet de `objetsExclus` ; inconnue : table absente, ou un effet de l'objet absent de la table. */
  etat: "joue" | "partiel" | "non-joue" | "inconnue";
  /** Effets actifs exploités, rang par rang (effet absent de la table : compté, faute de savoir). */
  exploite: boolean[];
  /** Effets actifs non exploités par l'IA, avec la raison lue dans la table. */
  nonExploites: { id: number; nom: string; raison: string }[];
  raison: string | null;
};

/**
 * Classement d'un objet (`id` : id d'une puce, `item` d'une arme ; `effects` : ses effets actifs, les passifs n'entrent pas) :
 * « non joué » s'il est exclu ; sinon chaque effet est exploité si son niveau n'est pas `ignore` et que l'objet n'est pas dans
 * son `nonExploiteSur` ; « joué » si tous le sont, « partiel » sinon ; un effet absent de la table : « inconnue ».
 */
export function classify(kind: "weapon" | "chip", id: number, effects: { id?: unknown }[], table: CompatTable | null): Classified {
  const ids = effects.map((e) => Number(e?.id));
  if (!table) return { etat: "inconnue", exploite: ids.map(() => true), nonExploites: [], raison: "table de compatibilité indisponible" };
  const excl = table.objetsExclus.find((o) => o.type === kind && o.id === id);
  if (excl) return { etat: "non-joue", exploite: ids.map(() => false), nonExploites: [], raison: excl.raison || "jamais lancé par l'IA" };
  const exploite: boolean[] = [];
  const nonExploites: Classified["nonExploites"] = [];
  let unknown = false;
  for (const effectId of ids) {
    const e = table.effets.find((x) => x.id === effectId);
    if (!e) {
      unknown = true;
      exploite.push(true);
      continue;
    }
    const here = e.nonExploiteSur.some((r) => r.type === kind && r.id === id);
    const ok = e.niveau !== "ignore" && !here;
    exploite.push(ok);
    if (!ok) nonExploites.push({ id: effectId, nom: e.nom, raison: e.detail ?? (here ? "non exploité sur cet objet" : "jamais exploité par l'IA") });
  }
  const etat = unknown ? "inconnue" : nonExploites.length ? "partiel" : "joue";
  return { etat, exploite, nonExploites, raison: unknown ? "un effet de l'objet manque à la table" : null };
}

/** Durée de garde d'un état de la table : 1 h lue, 5 min absente, illisible ou d'un schéma inconnu. */
export const compatTtl = (etat: CompatState["etat"]) => (etat === "lue" ? TTL_MS : SHORT_TTL_MS);

/**
 * Table de compatibilité du dépôt d'IA de l'appelant (`cache/compat-{uid}-{dépôt}`), gardée selon `compatTtl` : 1 h lue ;
 * fichier absent (404), trop gros ou illisible : 5 min. GitHub injoignable : rien n'est rangé, la dernière table connue sert.
 */
export async function loadCompat(uid: string, admin: boolean): Promise<CompatState> {
  const repo = await repoOf(uid, admin);
  if (!repo) return { etat: "sans-depot", detail: "aucun dépôt d'IA choisi", repo: null, table: null };
  const path = `cache/compat-${uid}-${encodeURIComponent(repo.name)}`;
  return cached<CompatState>(path, TTL_MS, async () => {
    const kept = (value: CompatState) => ({ value, keep: true, ttlMs: compatTtl(value.etat) });
    try {
      const raw = await gh<unknown>(repo, `/contents/${COMPAT_PATH}`, { headers: { Accept: "application/vnd.github.raw+json" } }, MAX_BYTES);
      const p = parseCompat(raw);
      if ("table" in p) {
        const detail = `${p.table.effets.length} effets, ${p.table.objetsExclus.length} objets exclus` +
          (p.table.ignorees ? `, ${p.table.ignorees} entrée(s) illisible(s) écartée(s)` : "");
        return kept({ etat: "lue", detail, repo: repo.name, table: p.table });
      }
      return kept({ etat: p.etat, detail: p.detail, repo: repo.name, table: null });
    } catch (e: any) {
      const msg = String(e?.message ?? e);
      if (/\(404\)/.test(msg)) return kept({ etat: "absente", detail: `${COMPAT_PATH} absent de ${repo.name}`, repo: repo.name, table: null });
      if (e instanceof HttpsError && e.code === "failed-precondition") {
        return kept({ etat: "illisible", detail: msg, repo: repo.name, table: null });
      }
      console.error(`Table de compatibilité de ${repo.name} illisible`, msg);
      return { value: { etat: "illisible", detail: `lecture impossible : ${msg}`, repo: repo.name, table: null }, keep: false };
    }
  });
}
