const test = require("node:test");
const assert = require("node:assert");
const { parseLevels, parseWeights, parseArray, lifeArrayOf, tsArray } = require("../lib/aiSource.js");

const LEVELS = `// x
/** Attaque (\`attack\`) : prix d'un point. */
export const ATTACK = {
	/** Frapper est le but. */
	principal: 1,
	/**
	 * Frappe d'appoint.
	 */
	appoint: 0.4
} as const

/** Survie. */
export const SURVIVAL = {
	/** Rien. */
	kamikaze: 0,
	/** Tout. */
	important: 1
} as const`;

test("niveaux nommés : groupes, valeurs et commentaires", () => {
  const g = parseLevels(LEVELS);
  assert.deepStrictEqual(g.map((x) => x.name), ["ATTACK", "SURVIVAL"]);
  assert.strictEqual(g[0].doc, "Attaque (`attack`) : prix d'un point.");
  assert.deepStrictEqual(g[0].levels[1], { name: "appoint", value: 0.4, doc: "Frappe d'appoint." });
  assert.strictEqual(g[1].doc, "Survie.");
});

test("poids du profil : niveau nommé ou nombre", () => {
  const w = parseWeights("const p = new LeekProfile({\n\tattack: ATTACK.principal,\n\tkill: 0.3\n})\nconst b = new LeekProfile(BULB_WEIGHTS)");
  assert.deepStrictEqual(w, [
    { key: "attack", group: "ATTACK", level: "principal", value: null },
    { key: "kill", group: null, level: null, value: 0.3 },
  ]);
});

test("répliques : chaînes échappées, récit par nom, tableau rendu", () => {
  const src = 'export const SPEECH_RIP = [\n\t"Tu l\'as \\"bien\\" méritée!",\n\t"Grille."\n]\nconst M = new Map([\n\t["alcoleek", SPEECH_ALCOLEEK_LIFE],\n])';
  assert.deepStrictEqual(parseArray(src, "SPEECH_RIP"), ['Tu l\'as "bien" méritée!', "Grille."]);
  assert.strictEqual(parseArray(src, "SPEECH_X"), null);
  assert.strictEqual(lifeArrayOf(src, "Alcoleek"), "SPEECH_ALCOLEEK_LIFE");
  assert.strictEqual(lifeArrayOf(src, "Kassbi"), "SPEECH_LEEK_LIFE");
  assert.strictEqual(tsArray("A", ['a "b"']), 'export const A = [\n  "a \\"b\\""\n];');
});

test("répliques : un « ] » dans une chaîne ne coupe pas le tableau", () => {
  const src = 'export const A = [\n  "Prends [ça] !",\n  "Fin."\n]\nexport const B = [\n  "\\x41"\n]';
  assert.deepStrictEqual(parseArray(src, "A"), ["Prends [ça] !", "Fin."]);
  assert.strictEqual(parseArray(src, "B"), null);
});
