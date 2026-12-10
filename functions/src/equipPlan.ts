/**
 * Résolution d'un équipement demandé par identifiants de modèle (cible d'une recommandation : `item`, `replaces`) en
 * actions Leek Wars : pile d'inventaire à ajouter, objet porté à retirer. Fonction pure, testée par `test/equipPlan.test.js`.
 */

export type Kind = "weapon" | "chip";

/** Raison d'un refus, renvoyée à l'app dans `details.reason` de l'erreur. */
export type EquipReason = "not-in-inventory" | "level-too-low" | "choose-replacement";

export type EquipLeek = {
  level: number;
  weapons?: { id: number; template: number }[];
  chips?: { id: number; template: number }[];
  maxWeapons?: number | null;
  maxChips?: number | null;
};

export type EquipPlan =
  | { status: "already"; name: string }
  | { status: "error"; reason: EquipReason; message: string }
  | {
      status: "do";
      add: { pileId: number; template: number; name: string };
      remove: { id: number; template: number; name: string } | null;
    };

export const itemName = (catalog: Record<string, any>, kind: Kind, id: number): string => {
  const info = catalog[`${kind}_${id}`];
  return (info?.fr ?? info?.name ?? `#${id}`) as string;
};

/**
 * Ordre des contrôles : déjà porté (pas une erreur), présent en inventaire, niveau, emplacement. `replaces` n'est retiré
 * que si les emplacements sont pleins ; il doit alors être porté, sinon l'éleveur doit choisir l'objet à retirer.
 */
export function planEquip(
  kind: Kind, item: number, replaces: number | null, leek: EquipLeek, inventory: any, catalog: Record<string, any>,
): EquipPlan {
  const name = itemName(catalog, kind, item);
  const worn = (kind === "weapon" ? leek.weapons : leek.chips) ?? [];
  if (worn.some((x) => x.template === item)) return { status: "already", name };

  const stock: any[] = inventory?.[kind === "weapon" ? "weapons" : "chips"] ?? [];
  const pile = stock.find((x) => x?.template === item && (x.quantity ?? 1) > 0);
  if (!pile) {
    return { status: "error", reason: "not-in-inventory", message: `${name} n'est pas dans l'inventaire du compte : achète-le ou lance une synchro.` };
  }

  const level = catalog[`${kind}_${item}`]?.level;
  if (typeof level === "number" && level > leek.level) {
    return { status: "error", reason: "level-too-low", message: `${name} demande le niveau ${level}, le poireau est niveau ${leek.level}.` };
  }

  const max = kind === "weapon" ? leek.maxWeapons : leek.maxChips;
  const add = { pileId: Number(pile.id), template: item, name };
  if (typeof max !== "number" || worn.length < max) return { status: "do", add, remove: null };

  const out = replaces == null ? undefined : worn.find((x) => x.template === replaces);
  if (!out) {
    const why = replaces == null ? "" : ` (${itemName(catalog, kind, replaces)} n'est pas équipé)`;
    return {
      status: "error", reason: "choose-replacement",
      message: `Les ${max} emplacements sont pris${why} : choisis l'objet à retirer pour équiper ${name}.`,
    };
  }
  return { status: "do", add, remove: { id: Number(out.id), template: out.template, name: itemName(catalog, kind, out.template) } };
}
