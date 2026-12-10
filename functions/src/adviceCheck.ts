import type { Candidate, Dossier, Gains, Option } from "./dossier";
import type { Target } from "./targets";

/**
 * Contrôle d'ensemble des conseils de Claude, après la vérification de chaque cible (`targets.checkTarget`) : un conseil
 * d'objet vise une option chiffrée du dossier (objet et objet remplacé identiques), deux conseils ne visent pas le même
 * emplacement ni le même objet, les ajouts tiennent dans les emplacements libres, les achats dans les habs, deux conseils
 * de capital ne touchent pas la même caractéristique et tiennent ensemble dans le capital libre. Un conseil fautif est
 * retiré avec sa raison, jamais réparé. Les chiffres affichés viennent du dossier (`chiffres`), pas du texte de Claude.
 * Fonctions pures testées par `test/adviceCheck.test.js`.
 */

export type Proposed = {
  type: "capital" | "arme" | "puce";
  /** Option du dossier choisie par Claude (vide pour le capital). */
  option: string;
  /** Cible vérifiée par `checkTarget`, ou null si elle a été refusée (le conseil est alors déjà écarté). */
  target: Target | null;
};

export type Chiffres = {
  source: "dossier" | "calcul";
  option: string | null;
  gains: Gains;
  prix: number | null;
  obtention: "inventaire" | "a-acheter" | null;
  perteNonChiffree: string[];
  effetsNonChiffres: string[];
};
export type Verdict = { chiffres: Chiffres } | { error: string } | null;

/** Option du dossier par son identifiant, avec son candidat. */
export function findOption(d: Pick<Dossier, "candidats">, id: string): { c: Candidate; o: Option } | null {
  for (const c of d.candidats ?? []) {
    const o = c.options.find((x) => x.id === id);
    if (o) return { c, o };
  }
  return null;
}

/** Caractéristiques du capital en clair, pour les raisons de retrait. */
const STAT_NAMES: Record<string, string> = {
  life: "vie", strength: "force", wisdom: "sagesse", agility: "agilité", resistance: "résistance", science: "science",
  magic: "magie", frequency: "fréquence", cores: "cœurs", ram: "RAM", tp: "PT", mp: "PM",
};
const statName = (s: string) => STAT_NAMES[s] ?? s;

/**
 * Verdict de chaque conseil, dans l'ordre (le premier arrivé garde l'emplacement, le budget et le capital) : null pour un
 * conseil dont la cible est déjà refusée, `error` pour un conseil retiré ici (phrase pour l'éleveur, sans identifiant
 * interne), `chiffres` sinon. `prior` : conseils déjà donnés dans le fil, qui prennent leurs emplacements, habs et capital
 * avant `recs` (sans verdict rendu). `capitalGains` chiffre une répartition de capital vérifiée (même modèle que le dossier).
 */
export function checkSet(
  recs: Proposed[], d: Pick<Dossier, "candidats" | "emplacementsLibres" | "habs">, capital: number | null,
  capitalGains: (gains: Record<string, number>) => Gains, prior: Proposed[] = [],
): Verdict[] {
  const items = new Set<string>();
  const replaced = new Set<string>();
  const adds = { weapon: 0, chip: 0 };
  let spent = 0;
  let capitalSpent = 0;
  const stats = new Set<string>();
  const judge = (r: Proposed, priced: boolean): Verdict => {
    const t = r.target;
    if (!t) return null;
    if (t.type === "capital") {
      const overlap = Object.keys(t.gains).filter((s) => stats.has(s));
      if (overlap.length) return { error: `${overlap.map(statName).join(", ")} : déjà visée par un autre conseil de capital` };
      if (capital != null && capitalSpent + t.cost > capital) {
        return { error: `avec les autres conseils de capital, coût ${capitalSpent + t.cost} pour ${capital} capital libre` };
      }
      capitalSpent += t.cost;
      Object.keys(t.gains).forEach((s) => stats.add(s));
      return { chiffres: { source: "calcul", option: null, gains: priced ? capitalGains(t.gains) : {}, prix: null, obtention: null, perteNonChiffree: [], effetsNonChiffres: [] } };
    }
    const found = findOption(d, r.option);
    if (!found) return { error: "objet absent des candidats chiffrés par HQ pour ce poireau" };
    const { c, o } = found;
    if (c.kind !== t.kind || o.item !== t.item || o.replaces !== (t.replaces ?? 0)) {
      return { error: `la cible ne correspond pas au changement chiffré par HQ (${c.nom}${o.remplaceNom ? ` à la place de ${o.remplaceNom}` : " ajouté"})` };
    }
    const key = `${t.kind}_${t.item}`;
    if (items.has(key)) return { error: `${c.nom} est déjà conseillé` };
    if (t.replaces) {
      const slot = `${t.kind}_${t.replaces}`;
      if (replaced.has(slot)) return { error: `${o.remplaceNom ?? "cet objet"} est déjà remplacé par un autre conseil` };
      replaced.add(slot);
    } else {
      const free = t.kind === "weapon" ? d.emplacementsLibres.armes : d.emplacementsLibres.puces;
      if (free != null && adds[t.kind] + 1 > free) return { error: `plus d'emplacement libre : un autre conseil le prend déjà` };
      adds[t.kind]++;
    }
    if (c.obtention === "a-acheter" && d.habs != null && spent + c.prix > d.habs) {
      return { error: `avec les autres achats conseillés, ${spent + c.prix} habs pour ${d.habs} sur le compte` };
    }
    if (c.obtention === "a-acheter") spent += c.prix;
    items.add(key);
    return {
      chiffres: {
        source: "dossier", option: o.id, gains: o.gains, prix: c.prix, obtention: c.obtention,
        perteNonChiffree: o.perteNonChiffree, effetsNonChiffres: c.effetsNonChiffres,
      },
    };
  };
  prior.forEach((r) => judge(r, false));
  return recs.map((r) => judge(r, true));
}

type Weight = { key: string; group: string | null; level: string | null };
type Group = { name: string; levels: { name: string }[] };

/** Entrée de `requestAiChange` pour un changement de profil : l'app ouvre le ticket avec, tel quel. */
export type ProfilTicket = { leekId: number; kind: "profil"; weights: Record<string, string>; note: string };

/**
 * Conseil de profil de Claude (`poids` : [{cle, niveau}]) contrôlé contre le livre lu dans le dépôt : poids existant, niveau
 * nommé de son groupe, différent de l'actuel, une fois chacun. null : aucun changement proposé ; `error` : conseil retiré.
 */
export function checkProfil(
  raw: { poids?: { cle?: unknown; niveau?: unknown }[]; raison?: unknown } | null | undefined, leekId: number,
  weights: Weight[], groups: Group[],
): { ticket: ProfilTicket } | { error: string } | null {
  const list = Array.isArray(raw?.poids) ? raw!.poids : [];
  if (!list.length) return null;
  if (!weights.length) return { error: "aucun livre lisible pour ce poireau : profil inconnu" };
  const out: Record<string, string> = {};
  for (const p of list) {
    const key = String(p?.cle ?? "");
    const level = String(p?.niveau ?? "");
    const w = weights.find((x) => x.key === key);
    if (!w) return { error: `poids inconnu : ${key.slice(0, 40)}` };
    if (!w.group) return { error: `${key} est écrit en nombre dans le livre : pas de niveau nommé à proposer` };
    if (!groups.find((g) => g.name === w.group)?.levels.some((l) => l.name === level)) {
      return { error: `niveau inconnu pour ${key} : ${level.slice(0, 40)}` };
    }
    if (key in out) return { error: `${key} proposé deux fois` };
    if (w.level === level) return { error: `${key} est déjà au niveau ${level}` };
    out[key] = level;
  }
  return { ticket: { leekId, kind: "profil", weights: out, note: String(raw?.raison ?? "").trim().slice(0, 1000) } };
}
