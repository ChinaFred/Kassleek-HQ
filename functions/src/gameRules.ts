/**
 * Règles du jeu et valeurs réelles des objets, pour les recommandations (J9) : texte de règles envoyé à Claude et calculs
 * purs (valeur d'un objet selon les caractéristiques du poireau, usage réel des objets dans les combats, garde du
 * remplacement). Formules du moteur officiel (leek-wars-generator), les mêmes que la fiche d'un objet de l'app
 * (`lib/features/equipe/item_detail.dart`) : un changement se fait des deux côtés.
 */

/** Caractéristique du lanceur qui multiplie chaque type d'effet (`1 + carac/100`, la vie : `vie/100`). */
/** Seuils de la garde du remplacement : objet servi dans au moins PART % d'au moins MIN combats analysés. */
export const GUARD_PART = 50;
export const GUARD_MIN = 10;

export const SCALING: Record<number, string> = {
  1: "strength", 2: "wisdom", 12: "wisdom", 5: "resistance", 6: "resistance", 20: "agility",
  3: "science", 4: "science", 7: "science", 8: "science", 21: "science", 22: "science", 25: "science", 30: "science", 45: "science",
  13: "magic", 17: "magic", 18: "magic", 19: "magic", 24: "magic", 47: "magic", 48: "magic", 28: "life",
};
/** Effets bruts : aucune caractéristique ne les modifie, seul le critique s'applique. */
export const RAW = new Set([31, 32, 37, 38, 39, 40, 41, 42, 44, 52, 54, 57]);
export const CRITICAL_FACTOR = 1.3;

export const RULES = `Règles du jeu (moteur officiel Leek Wars), à appliquer pour juger un objet :
- Valeur d'un effet = (valeur1 + jet × valeur2, jet entre 0 et 1) × multiplicateur de la caractéristique du LANCEUR :
  dégâts × (1 + force/100) ; soin et vie max × (1 + sagesse/100) ; boucliers relatif et absolu × (1 + résistance/100) ;
  boosts (force, agilité, PT, PM…) × (1 + science/100) ; poison et affaiblissements × (1 + magie/100).
  Effets bruts (bouclier relatif brut, etc.) : aucune caractéristique, seul le critique.
- Critique : chance = agilité/1000, facteur 1,3 sur tous les effets de l'objet.
- Vol de vie = dégâts infligés après boucliers × sagesse/1000 : il vient de la sagesse du poireau, jamais de l'objet.
- Bouclier absolu : retranché de chaque coup reçu ; bouclier relatif : pourcentage retiré de chaque coup.
- PT : budget par tour. Une arme : tirs limités par « utilisations par tour » et par les PT ; prendre une autre arme en
  main coûte 1 PT. Une puce : « récupération » = tours d'attente entre deux lancers (0 : à chaque tour).
- Portée min-max en cases et ligne de vue. Effet « pendant n tours » : sa valeur compte à chaque tour de sa durée.
- Les emplacements d'armes et de puces sont limités : équiper un objet en retire un autre quand tout est pris.
Comment joue l'IA de l'éleveur : à chaque tour, son livre essaie des plans et garde celui au meilleur score
= somme de poids × terme du tour (dégâts, mise à mort, PV perdus attendus, soin de soi, soin d'allié, boost d'allié,
approche, survie). Les poids du poireau sont fournis (« profil ») quand ils sont connus. Un objet ne sert que si un plan
qui l'utilise gagne au score : un effet dont le poids est faible ou nul sert peu. L'usage réel de chaque objet équipé
est fourni (« usages », par combat analysé, victoires et défaites séparées).
Méthode obligatoire pour une arme ou une puce :
1. Calcule la valeur réelle avec les caractéristiques du poireau (« valeurs » du catalogue : moyenne par usage, par PT,
   critique moyen compris), pas la valeur brute.
2. Pour un remplacement, compare dans « facts » l'objet retiré et l'objet proposé : effet, valeur réelle, valeur par PT,
   récupération, portée, usage réel de l'objet retiré. Règle stricte, appliquée telle quelle par le serveur : un objet
   équipé dont « partCombats » vaut au moins ${GUARD_PART} %, sur au moins ${GUARD_MIN} combats analysés, ne se retire QUE pour un
   objet dont le premier effet est du même type et dont « principalParPT » est strictement plus grand. Sinon, ne propose
   pas ce remplacement : prends un emplacement libre, ou retire plutôt un objet peu utilisé ; s'il n'y en a pas, dis-le.
3. Vérifie que l'effet sert le profil (poids non nul) et le rôle du poireau (soigneur, frappeur, soutien).
4. Ne propose pas un objet que tu ne sais pas chiffrer : dis ce qui manque.`;

const num = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : 0);
const round1 = (v: number) => Math.round(v * 10) / 10;

/** Valeur moyenne d'un effet pour un lanceur aux caractéristiques `stats`, critique moyen compris. */
export function effectValue(e: any, stats: Record<string, number>) {
  const id = Number(e?.id);
  const stat = SCALING[id] ?? null;
  const base = num(e?.value1) + num(e?.value2) / 2;
  const mult = stat === "life" ? num(stats.life) / 100 : stat ? 1 + num(stats[stat]) / 100 : 1;
  const crit = stat || RAW.has(id) ? 1 + (CRITICAL_FACTOR - 1) * Math.min(1, num(stats.agility) / 1000) : 1;
  return { id, stat, moyenne: round1(base * mult * crit) };
}

/** Valeurs réelles d'un objet du catalogue : par effet, et l'effet principal (premier) par PT. */
export function itemValues(item: any, stats: Record<string, number>) {
  const effects = (item?.effects ?? []).map((e: any) => effectValue(e, stats));
  const main = effects[0] ?? null;
  const cost = typeof item?.cost === "number" && item.cost > 0 ? item.cost : null;
  return {
    effets: effects.map((v: any) => ({ type: v.id, carac: v.stat, moyenne: v.moyenne })),
    principalParPT: main && cost ? round1(main.moyenne / cost) : null,
  };
}

type UsageRow = { result: string | null; uses: Record<string, number> | null };

/**
 * Usage réel de chaque objet (clé du catalogue) sur les combats avec détail : part des combats où il sert, usages moyens
 * par combat, séparément pour victoires et défaites.
 */
export function usageByItem(rows: UsageRow[]) {
  const withDetail = rows.filter((r) => r.uses);
  const n = withDetail.length;
  const out: Record<string, { partCombats: number; parCombat: number; partVictoires: number | null; partDefaites: number | null }> = {};
  const keys = new Set(withDetail.flatMap((r) => Object.keys(r.uses!)));
  const part = (list: UsageRow[], k: string) => (list.length ? Math.round((100 * list.filter((r) => (r.uses![k] ?? 0) > 0).length) / list.length) : null);
  const wins = withDetail.filter((r) => r.result === "win");
  const losses = withDetail.filter((r) => r.result === "loss");
  for (const k of keys) {
    out[k] = {
      partCombats: part(withDetail, k)!,
      parCombat: round1(withDetail.reduce((s, r) => s + (r.uses![k] ?? 0), 0) / n),
      partVictoires: part(wins, k),
      partDefaites: part(losses, k),
    };
  }
  return { combats: n, objets: out };
}


/**
 * Garde du remplacement : un objet très utilisé ne se retire que pour un objet de même effet principal, de meilleure
 * valeur par PT. Rend la raison du refus, ou null.
 */
export function replacementProblem(
  replaced: { key: string; name: string; info: any }, proposed: { name: string; info: any },
  usage: ReturnType<typeof usageByItem> | null, stats: Record<string, number>,
): string | null {
  const u = usage?.objets?.[replaced.key];
  if (!usage || usage.combats < GUARD_MIN || !u || u.partCombats < GUARD_PART) return null;
  const a = itemValues(replaced.info, stats);
  const b = itemValues(proposed.info, stats);
  const sameEffect = a.effets[0] && b.effets[0] && a.effets[0].type === b.effets[0].type;
  if (sameEffect && a.principalParPT != null && b.principalParPT != null && b.principalParPT > a.principalParPT) return null;
  return `${replaced.name} sert dans ${u.partCombats} % des ${usage.combats} combats analysés ; ${proposed.name} ne fait pas le même travail mieux par PT` +
    (a.principalParPT != null && b.principalParPT != null ? ` (${b.principalParPT} contre ${a.principalParPT} par PT)` : "");
}
