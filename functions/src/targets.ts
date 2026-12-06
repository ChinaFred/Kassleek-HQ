import { baseStat, capitalPrice, COSTS } from "./capital";
import { replacementProblem, usageByItem } from "./gameRules";

/**
 * Vérification des cibles structurées proposées par Claude (J9). Fonction pure, testée par `test/targets.test.js`.
 * Une cible invalide n'est jamais corrigée : elle est rejetée avec sa raison, que l'app affiche.
 */

export type AdviceType = "capital" | "arme" | "puce";

/** Cible telle que le schéma de réponse la demande à Claude : 0 = absent pour `item` et `replaces`. */
export type RawTarget = { gains?: { stat: string; gain: number }[]; item?: number; replaces?: number };

export type LeekState = {
  level: number;
  capital: number | null | undefined;
  baseStats?: Record<string, number> | null;
  weapons?: { template: number }[];
  chips?: { template: number }[];
  maxWeapons?: number | null;
  maxChips?: number | null;
};

export type CapitalTarget = { type: "capital"; gains: Record<string, number>; cost: number; capital: number };
export type ItemTarget = {
  type: "arme" | "puce"; kind: "weapon" | "chip"; item: number; name: string; level: number;
  replaces: number | null; replacesName: string | null; status: "inventaire" | "a-acheter";
};
export type Target = CapitalTarget | ItemTarget;
export type Checked = { target: Target } | { error: string };

const nameOf = (info: any, id: number) => (info?.fr ?? info?.name ?? `#${id}`) as string;

/** Capital libre utilisable par une recommandation, ou la raison pour laquelle il ne l'est pas. */
export function capitalProblem(leek: LeekState): string | null {
  if (leek.capital == null) return "capital libre inconnu (synchro sans session Leek Wars)";
  if (leek.capital <= 0) return "aucun capital libre";
  if (!leek.baseStats || typeof leek.baseStats !== "object") return "points déjà ajoutés inconnus : lance une synchro";
  return null;
}

function checkCapital(raw: RawTarget, leek: LeekState): Checked {
  const problem = capitalProblem(leek);
  if (problem) return { error: problem };
  const list = Array.isArray(raw.gains) ? raw.gains : [];
  if (!list.length) return { error: "aucun gain indiqué" };
  const gains: Record<string, number> = {};
  let cost = 0;
  for (const g of list) {
    const stat = String(g?.stat ?? "");
    const gain = g?.gain;
    if (!COSTS[stat]) return { error: `caractéristique inconnue « ${stat} »` };
    if (stat in gains) return { error: `${stat} indiquée deux fois` };
    if (!Number.isInteger(gain) || gain <= 0 || gain > 100_000) return { error: `gain invalide pour ${stat} : ${gain}` };
    const added = (leek.baseStats![stat] ?? baseStat(stat, leek.level)) - baseStat(stat, leek.level);
    const price = capitalPrice(stat, added, gain);
    if (price.gain !== gain) {
      return { error: `+${gain} ${stat} n'existe pas sur le site : le palier donne +${price.gain} pour ${price.cost} capital` };
    }
    gains[stat] = gain;
    cost += price.cost;
  }
  if (cost > leek.capital!) return { error: `coût ${cost} capital, le poireau n'en a que ${leek.capital}` };
  return { target: { type: "capital", gains, cost, capital: leek.capital! } };
}

/** Garde du remplacement : usage réel des objets et caractéristiques du poireau (`gameRules.replacementProblem`). */
export type Guard = { usage: ReturnType<typeof usageByItem> | null; stats: Record<string, number> };

/**
 * Comment l'éleveur peut obtenir un objet : déjà dans l'inventaire du compte, ou achetable au marché de Leek Wars
 * (`buyable`, recopié du marché par la synchro). null : ni l'un ni l'autre (objet spécial, retiré du marché ou inconnu).
 */
export function obtainable(kind: "weapon" | "chip", item: number, info: any, inventory: any): "inventaire" | "a-acheter" | null {
  const stock: any[] = inventory?.[kind === "weapon" ? "weapons" : "chips"] ?? [];
  if (stock.some((x) => x?.template === item)) return "inventaire";
  return info?.buyable === true ? "a-acheter" : null;
}

function checkItem(
  type: "arme" | "puce", raw: RawTarget, leek: LeekState, inventory: any, catalog: Record<string, any>, guard?: Guard,
): Checked {
  const kind = type === "arme" ? "weapon" : "chip";
  const label = type === "arme" ? "arme" : "puce";
  const item = raw.item;
  if (!Number.isInteger(item) || item! <= 0) return { error: `aucune ${label} indiquée` };
  const info = catalog[`${kind}_${item}`];
  if (!info || info.kind !== kind) return { error: `${label} #${item} absente du catalogue` };
  const name = nameOf(info, item!);
  if (typeof info.level !== "number") return { error: `niveau requis de ${name} inconnu` };
  if (info.level > leek.level) return { error: `${name} demande le niveau ${info.level}, le poireau est niveau ${leek.level}` };
  const worn = (kind === "weapon" ? leek.weapons : leek.chips) ?? [];
  if (worn.some((x) => x.template === item)) return { error: `${name} est déjà équipée` };
  let replaces: number | null = null;
  let replacesName: string | null = null;
  if (Number.isInteger(raw.replaces) && raw.replaces! > 0) {
    replaces = raw.replaces!;
    replacesName = nameOf(catalog[`${kind}_${replaces}`], replaces);
    if (!worn.some((x) => x.template === replaces)) return { error: `${replacesName} n'est pas équipée sur ce poireau` };
    if (guard) {
      const problem = replacementProblem(
        { key: `${kind}_${replaces}`, name: replacesName, info: catalog[`${kind}_${replaces}`] },
        { name, info }, guard.usage, guard.stats,
      );
      if (problem) return { error: problem };
    }
  }
  const max = kind === "weapon" ? leek.maxWeapons : leek.maxChips;
  if (typeof max === "number" && replaces === null && worn.length >= max) {
    return { error: `les ${max} emplacements sont pris et la cible ne dit pas quel objet remplacer` };
  }
  const status = obtainable(kind, item!, info, inventory);
  if (!status) return { error: `${name} n'est ni dans l'inventaire ni en vente au marché de Leek Wars` };
  return { target: { type, kind, item: item!, name, level: info.level, replaces, replacesName, status } };
}

/** Vérifie la cible d'une recommandation ou d'une réponse contre l'état du poireau, l'inventaire et le catalogue. */
export function checkTarget(
  type: AdviceType, raw: RawTarget | null | undefined, leek: LeekState, inventory: any, catalog: Record<string, any>,
  guard?: Guard,
): Checked {
  if (!raw || typeof raw !== "object") return { error: "cible absente" };
  return type === "capital" ? checkCapital(raw, leek) : checkItem(type, raw, leek, inventory, catalog, guard);
}
