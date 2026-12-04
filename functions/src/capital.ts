/**
 * Coût du capital, côté serveur : même table que `lib/features/equipe/caracteristiques.dart` (`_costs`,
 * `capitalPrice`), reprise du front officiel (`src/model/costs.ts`). Le client s'en sert pour afficher les boutons
 * d'ajout, le serveur pour vérifier une recommandation de capital. `functions/test/capital.test.js` rejoue les cas
 * de `test/capital_test.dart` : un changement de table se fait des deux côtés, avec ses cas dans les deux suites.
 */

/** À partir de `step` points déjà ajoutés, `capital` points donnent `sup` points de caractéristique. */
type Step = readonly [step: number, capital: number, sup: number];

const range = (n: number, f: (i: number) => Step): Step[] => Array.from({ length: n }, (_, i) => f(i));
const PRIMARY: Step[] = [[0, 1, 2], [200, 1, 1], [400, 2, 1], [600, 3, 1]];

export const COSTS: Record<string, readonly Step[]> = {
  life: [[0, 1, 4], [1000, 1, 3], [2000, 1, 2]],
  strength: PRIMARY,
  wisdom: PRIMARY,
  agility: PRIMARY,
  resistance: PRIMARY,
  science: PRIMARY,
  magic: PRIMARY,
  frequency: [[0, 1, 1]],
  cores: range(9, (i) => [i, 20 + 10 * i, 1]),
  ram: range(9, (i) => [i, 20 + 10 * i, 1]),
  tp: range(15, (i) => [i, 30 + 5 * i, 1]),
  mp: range(9, (i) => [i, 20 + 20 * i, 1]),
};

/** Valeur d'une caractéristique sans capital ni équipement (`baseStatFor` du front officiel). */
export function baseStat(stat: string, level: number): number {
  switch (stat) {
    case "life": return 100 + (level - 1) * 3;
    case "frequency": return 100;
    case "cores": return 1;
    case "ram": return 6;
    case "tp": return 10;
    case "mp": return 3;
    default: return 0;
  }
}

/**
 * Coût en capital et gain obtenu pour ajouter au moins `q` points à `stat`, déjà augmentée de `added` (`buttonCost`
 * du front officiel : le palier se lit sur le total déjà ajouté). Le gain peut dépasser `q` (force : +2 par point).
 */
export function capitalPrice(stat: string, added: number, q: number): { cost: number; gain: number } {
  const steps = COSTS[stat];
  if (!steps) throw new Error(`Caractéristique inconnue : ${stat}`);
  let cost = 0;
  let gain = 0;
  while (gain < q) {
    let i = 0;
    while (i < steps.length && steps[i][0] <= added + gain) i++;
    const s = steps[i === 0 ? 0 : i - 1];
    cost += s[1];
    gain += s[2];
  }
  return { cost, gain };
}
