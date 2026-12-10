const test = require("node:test");
const assert = require("node:assert");
const { checkSet, checkProfil, findOption } = require("../lib/adviceCheck.js");

// Dossier réduit : une puce à acheter (2 options), une arme d'inventaire, 1 emplacement de puce libre, 5 000 habs.
const g = (delta) => ({ degats: { avant: 50, apres: 50 + delta, delta, pct: Math.round(2 * delta) } });
const dossier = {
  habs: 5000,
  emplacementsLibres: { armes: 0, puces: 1 },
  candidats: [
    { id: "c1", kind: "chip", item: 8, nom: "protein", prix: 3520, obtention: "a-acheter", effetsNonChiffres: [],
      options: [{ id: "c1-1", item: 8, replaces: 0, remplaceNom: null, gains: g(38), perteNonChiffree: [] },
        { id: "c1-2", item: 8, replaces: 18, remplaceNom: "spark", gains: g(37.3), perteNonChiffree: [] }] },
    { id: "c2", kind: "chip", item: 15, nom: "motivation", prix: 3560, obtention: "a-acheter", effetsNonChiffres: [],
      options: [{ id: "c2-1", item: 15, replaces: 0, remplaceNom: null, gains: g(2.5), perteNonChiffree: [] },
        { id: "c2-2", item: 15, replaces: 18, remplaceNom: "spark", gains: g(1.4), perteNonChiffree: [] }] },
    { id: "c3", kind: "weapon", item: 46, nom: "flame_thrower", prix: 0, obtention: "inventaire", effetsNonChiffres: [],
      options: [{ id: "c3-1", item: 46, replaces: 38, remplaceNom: "machine_gun", gains: g(49.6), perteNonChiffree: [] }] },
  ],
};
const chip = (option, item, replaces) => ({ type: "puce", option, target: { type: "puce", kind: "chip", item, replaces: replaces || null } });
const capital = (gains, cost) => ({ type: "capital", option: "", target: { type: "capital", gains, cost, capital: 15 } });
const noCapital = () => ({});
const errors = (v) => v.map((x) => (x && "error" in x ? x.error : x && x.chiffres.option));

test("option du dossier : chiffres repris tels quels ; option absente ou incohérente retirée", () => {
  const v = checkSet([chip("c1-1", 8), chip("zz", 8), chip("c2-2", 15, 19)], dossier, 15, noCapital);
  assert.deepStrictEqual(v[0], { chiffres: { source: "dossier", option: "c1-1", gains: g(38), prix: 3520, obtention: "a-acheter", perteNonChiffree: [], effetsNonChiffres: [] } });
  // Raisons lisibles par l'éleveur : aucun identifiant interne d'option (« c2-2 »).
  assert.strictEqual(v[1].error, "objet absent des candidats chiffrés par HQ pour ce poireau");
  assert.strictEqual(v[2].error, "la cible ne correspond pas au changement chiffré par HQ (motivation à la place de spark)");
  for (const x of v.slice(1)) assert.doesNotMatch(x.error, /\bc\d+-\d+\b|zz/);
  assert.strictEqual(findOption(dossier, "c3-1").c.nom, "flame_thrower");
});

test("contrôle d'ensemble : même objet, même emplacement, emplacements libres, habs cumulés", () => {
  // Même objet deux fois.
  assert.match(errors(checkSet([chip("c1-1", 8), chip("c1-2", 8, 18)], dossier, 15, noCapital))[1], /déjà conseillé/);
  // Deux puces à la place de l'étincelle.
  assert.match(errors(checkSet([chip("c1-2", 8, 18), chip("c2-2", 15, 18)], dossier, 15, noCapital))[1], /déjà remplacé/);
  // Deux ajouts pour un seul emplacement libre.
  assert.match(errors(checkSet([chip("c1-1", 8), chip("c2-1", 15)], dossier, 15, noCapital))[1], /plus d'emplacement libre/);
  // 3 520 + 3 560 habs pour 5 000 ; l'arme d'inventaire ne coûte rien.
  const v = checkSet([chip("c1-1", 8), chip("c2-2", 15, 18),
    { type: "arme", option: "c3-1", target: { type: "arme", kind: "weapon", item: 46, replaces: 38 } }], dossier, 15, noCapital);
  assert.deepStrictEqual(errors(v), ["c1-1", "avec les autres achats conseillés, 7080 habs pour 5000 sur le compte", "c3-1"]);
  // Cible déjà refusée par checkTarget : aucun verdict ici.
  assert.deepStrictEqual(checkSet([{ type: "puce", option: "c1-1", target: null }], dossier, 15, noCapital), [null]);
});

test("capital : une caractéristique par conseil, coût cumulé dans le capital libre, chiffres calculés", () => {
  const gains = (s) => ({ degats: { avant: 50, apres: 50 + s.strength, delta: s.strength, pct: null } });
  const v = checkSet([capital({ strength: 20 }, 15), capital({ strength: 2 }, 1), capital({ wisdom: 2 }, 1)], dossier, 15, gains);
  assert.deepStrictEqual(v[0].chiffres, { source: "calcul", option: null, gains: gains({ strength: 20 }), prix: null, obtention: null, perteNonChiffree: [], effetsNonChiffres: [] });
  assert.strictEqual(v[1].error, "force : déjà visée par un autre conseil de capital");
  assert.match(v[2].error, /coût 16 pour 15 capital libre/);
});

test("question dans un fil : les conseils déjà donnés gardent leurs emplacements, habs et capital", () => {
  const prior = [chip("c1-1", 8), capital({ strength: 20 }, 15)];
  // L'emplacement libre et 3 520 habs sont pris par la protéine conseillée plus tôt ; le capital aussi.
  assert.match(errors(checkSet([chip("c2-1", 15)], dossier, 15, noCapital, prior))[0], /plus d'emplacement libre/);
  assert.match(errors(checkSet([chip("c2-2", 15, 18)], dossier, 15, noCapital, prior))[0], /7080 habs pour 5000/);
  assert.match(errors(checkSet([chip("c1-2", 8, 18)], dossier, 15, noCapital, prior))[0], /protein est déjà conseillé/);
  assert.match(errors(checkSet([capital({ wisdom: 2 }, 1)], dossier, 15, noCapital, prior))[0], /coût 16 pour 15/);
  // Sans conseil antérieur : accepté.
  assert.deepStrictEqual(errors(checkSet([chip("c2-1", 15)], dossier, 15, noCapital)), ["c2-1"]);
});

test("profil : poids du livre, niveau nommé de son groupe, différent de l'actuel, ticket prêt pour requestAiChange", () => {
  const weights = [{ key: "degats", group: "poids", level: "moyen" }, { key: "survie", group: "poids", level: "fort" }, { key: "approche", group: null, level: null }];
  const groups = [{ name: "poids", levels: [{ name: "faible" }, { name: "moyen" }, { name: "fort" }] }];
  assert.strictEqual(checkProfil({ poids: [], raison: "" }, 7, weights, groups), null);
  assert.deepStrictEqual(checkProfil({ poids: [{ cle: "degats", niveau: "fort" }], raison: " frappe plus " }, 7, weights, groups),
    { ticket: { leekId: 7, kind: "profil", weights: { degats: "fort" }, note: "frappe plus" } });
  const err = (poids, w = weights) => checkProfil({ poids }, 7, w, groups).error;
  assert.match(err([{ cle: "x", niveau: "fort" }]), /poids inconnu/);
  assert.match(err([{ cle: "approche", niveau: "fort" }]), /écrit en nombre/);
  assert.match(err([{ cle: "degats", niveau: "énorme" }]), /niveau inconnu/);
  assert.match(err([{ cle: "survie", niveau: "fort" }]), /déjà au niveau fort/);
  assert.match(err([{ cle: "degats", niveau: "fort" }, { cle: "degats", niveau: "faible" }]), /deux fois/);
  assert.match(err([{ cle: "degats", niveau: "fort" }], []), /aucun livre lisible/);
});
