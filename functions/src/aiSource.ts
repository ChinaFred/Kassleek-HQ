/**
 * Lecture du code d'IA (dépôt de l'éleveur) pour J11 : poids du profil d'un livre `src/Main/<Poireau>_Book.ts`, niveaux nommés de
 * `WeightLevels.ts` et répliques de `Speeches.ts`. Fonctions pures, sans exécuter le code : expressions régulières sur la forme
 * documentée de ces fichiers. Une forme inattendue rend une liste vide, jamais une valeur inventée.
 */

/** `doc` : texte technique du commentaire ; `simple` : sa ligne `@simple` (phrase pour l'éleveur), null si absente. */
export type Level = { name: string; value: number; doc: string; simple: string | null };
export type Group = { name: string; doc: string; simple: string | null; levels: Level[] };
export type Weight = { key: string; group: string | null; level: string | null; value: number | null };

/** Commentaire `/** … *\/` nettoyé (étoiles et espaces de début de ligne retirés). */
const clean = (c: string) => c.replace(/^\/\*\*|\*\/$/g, "").split("\n").map((l) => l.replace(/^\s*\*\s?/, "").trim()).join(" ").trim();

/** Groupes de niveaux de `WeightLevels.ts` : `export const GROUPE = { /** doc *\/ niveau: valeur, … } as const`. */
/** Sépare la ligne `@simple …` d'un commentaire nettoyé du reste. */
export function splitSimple(text: string): { doc: string; simple: string | null } {
  const i = text.indexOf("@simple");
  if (i < 0) return { doc: text, simple: null };
  return { doc: text.slice(0, i).trim(), simple: text.slice(i + 7).trim().slice(0, 200) || null };
}

export function parseLevels(src: string): Group[] {
  const groups: Group[] = [];
  const re = /(\/\*\*[\s\S]*?\*\/)\s*export const ([A-Z_]+) = \{([\s\S]*?)\} as const/g;
  for (const m of src.matchAll(re)) {
    const levels: Level[] = [];
    for (const l of m[3].matchAll(/(\/\*\*[\s\S]*?\*\/)\s*([A-Za-z_]\w*)\s*:\s*(-?\d+(?:\.\d+)?)/g)) {
      levels.push({ name: l[2], value: Number(l[3]), ...splitSimple(clean(l[1])) });
    }
    // Le commentaire capturé peut englober les précédents : on garde le dernier bloc.
    const doc = m[1].slice(m[1].lastIndexOf("/**"));
    groups.push({ name: m[2], ...splitSimple(clean(doc)), levels });
  }
  return groups;
}

/** Poids du premier `new LeekProfile({ … })` d'un livre : `clé: GROUPE.niveau` ou `clé: nombre`. */
export function parseWeights(src: string): Weight[] {
  const m = /new LeekProfile\(\{([\s\S]*?)\}\)/.exec(src);
  if (!m) return [];
  const out: Weight[] = [];
  for (const l of m[1].matchAll(/(\w+)\s*:\s*(?:([A-Z_]+)\.(\w+)|(-?\d+(?:\.\d+)?))/g)) {
    out.push({ key: l[1], group: l[2] ?? null, level: l[3] ?? null, value: l[4] != null ? Number(l[4]) : null });
  }
  return out;
}

/** Chaînes d'un tableau `export const NOM = [ "…", … ]` de `Speeches.ts` ; null si le tableau manque. */
export function parseArray(src: string, name: string): string[] | null {
  // Le tableau se lit chaîne par chaîne : un « ] » à l'intérieur d'une réplique ne le coupe pas.
  const str = /"(?:[^"\\\n]|\\.)*"/.source;
  const m = new RegExp(`export const ${name} = \\[((?:\\s*${str}\\s*,?)*)\\s*\\]`).exec(src);
  if (!m) return null;
  try {
    return [...m[1].matchAll(new RegExp(str, "g"))].map((s) => JSON.parse(s[0]));
  } catch (e) {
    // Échappement valide en TypeScript mais pas en JSON (\x41, \') : tableau illisible plutôt qu'une ligne fausse.
    console.error(`Tableau ${name} illisible`, e);
    return null;
  }
}

/** Tableau du récit d'un poireau (`lifeLinesOf` : nom en minuscules, sinon `SPEECH_LEEK_LIFE`). */
export function lifeArrayOf(src: string, leekName: string): string {
  const n = leekName.toLowerCase();
  for (const m of src.matchAll(/\["([^"]+)",\s*([A-Z_]+)\]/g)) if (m[1] === n) return m[2];
  return "SPEECH_LEEK_LIFE";
}

/** Répliques communes à tous les poireaux, dans l'ordre de `speechGroups`, avec leur moment. */
export const SHARED_SPEECHES: { name: string; label: string }[] = [
  { name: "SPEECH_GREETINGS", label: "Salutations" },
  { name: "SPEECH_BEGIN", label: "Début de combat" },
  { name: "SPEECH_DAMAGES", label: "Dégâts infligés" },
  { name: "SPEECH_NOT_SHOOT", label: "Pas de tir" },
  { name: "SPEECH_RIP", label: "Adversaire mort" },
];

/** Tableau TypeScript d'un tableau de répliques, prêt à coller (chaînes JSON, donc échappées). */
export const tsArray = (name: string, lines: string[]) =>
  `export const ${name} = [\n${lines.map((l) => `  ${JSON.stringify(l)}`).join(",\n")}\n];`;
