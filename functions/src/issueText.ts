import { HttpsError } from "firebase-functions/v2/https";

/**
 * Garde du texte que HQ envoie dans une issue ou un commentaire GitHub du dépôt d'IA.
 *
 * Le dépôt d'IA applique, pousse et déploie sans relecture tout ticket de son propriétaire qui porte un bloc ```kassleek
 * (workflow « Ticket automatique » : `contains(github.event.issue.body, '```kassleek')`, insensible à la casse ; puis
 * `scripts/tickets/traiter.mjs` : /```kassleek/ et `ticket.mjs` : /```kassleek[ \t]*\r?\n([\s\S]*?)\r?\n```/g). Les tickets
 * sont ouverts avec le jeton de l'éleveur, donc comme propriétaire : un texte écrit par Claude ou venu d'un tiers (commentaire,
 * fiche, journal) ne doit jamais porter un tel bloc. Seul `requestAiChange` (aiSettings.ts) en pose un, construit par le code.
 */

/** Caractères invisibles ou de mise en forme qui peuvent couper un mot sans se voir (catégorie Unicode Cf, sélecteurs, remplissages). */
const INVISIBLE = /[\p{Cf}͏ᅟᅠ឴឵᠋-᠏ㅤ︀-️ﾠ]/gu;

/** Texte tel qu'un lecteur pourrait le reconstituer : compatibilité Unicode, entités de ` et ~, commentaires HTML et invisibles retirés. */
function reconstituted(text: string): string {
  return String(text ?? "")
    .normalize("NFKC")
    .replace(/<!--[\s\S]*?(?:-->|$)/g, "")
    .replace(/&(?:#0*96|#x0*60|grave|DiacriticalGrave);/gi, "`")
    .replace(/&(?:#0*126|#x0*7e|tilde);/gi, "~")
    .replace(INVISIBLE, "")
    .toLowerCase();
}

/**
 * Vrai si le texte contient une ouverture de bloc que le dépôt d'IA lit, ou pourrait lire après une retouche, comme un ticket
 * automatique : sur une même ligne, trois accents graves ou tildes (séparés ou non par des espaces, tabulations ou `>` de citation) puis « kassleek », quelle
 * que soit la casse, même coupé par des caractères invisibles, des entités ou un commentaire HTML. Plus large que le dépôt d'IA
 * à dessein : un faux positif refuse un ticket, un faux négatif déploie sans relecture.
 */
export function automaticBlockIn(text: string): boolean {
  const t = reconstituted(text);
  // Recherche du mot, puis examen des 400 caractères qui le précèdent sur sa ligne : temps linéaire, même sur un texte hostile.
  for (let i = t.indexOf("kassleek"); i >= 0; i = t.indexOf("kassleek", i + 1)) {
    const window = t.slice(Math.max(0, i - 400), i);
    if (/[`~]{3}$/.test(window.slice(window.lastIndexOf("\n") + 1).replace(/[ \t>]/g, ""))) return true;
  }
  return false;
}

/**
 * Texte libre rendu inoffensif pour GitHub : commentaires HTML retirés (texte caché à la relecture) ; `<` d'une balise remplacé
 * par « ‹ » (aucune balise, image ou lien HTML ne s'affiche, le texte reste lisible, y compris `<Poireau>`) ; `@` suivis d'un
 * espace insécable de largeur nulle (aucune notification) ; renvois vers un autre dépôt (`propriétaire/dépôt#12`,
 * `propriétaire/dépôt@sha`, adresses github.com) coupés de même (aucun lien croisé posé chez un tiers). Les `#12` du même dépôt
 * restent des liens.
 */
export function safeIssueText(text: string): string {
  return String(text ?? "")
    .replace(/<!--[\s\S]*?(?:-->|$)/g, "")
    .replace(/<(?=[A-Za-z!/?])/g, "‹")
    .replace(/@/g, "@​")
    .replace(/\b([A-Za-z0-9][A-Za-z0-9-]*\/[A-Za-z0-9._-]+)#(?=\d)/g, "$1#​")
    .replace(/\b(github)\.(com)\b/gi, "$1​.$2");
}

export const AUTOMATIC_BLOCK_REFUSAL =
  "Ce texte contient une ouverture de bloc « kassleek », que le dépôt d'IA appliquerait et déploierait sans relecture : " +
  "c'est le signe d'une injection (journal, fiche ou commentaire repris par Claude). Aucun ticket n'est ouvert.";

/**
 * Titre et corps d'une issue écrite à partir d'un texte libre (Claude, tiers), prêts à envoyer : rendus inoffensifs
 * (`safeIssueText`), puis refusés si l'entrée ou le résultat porte une ouverture de bloc automatique. Refuser plutôt que
 * réécrire : un tel bloc dans un texte de Claude n'a aucune raison légitime, c'est un signal d'injection à montrer à l'éleveur,
 * et une réécriture silencieuse laisserait passer une variante qu'elle n'aurait pas prévue. `trusted` : partie ajoutée telle
 * quelle par le code (pied de page), vérifiée elle aussi.
 */
export function guardedIssue(title: string, body: string, trusted = ""): { title: string; body: string } {
  const out = { title: safeIssueText(title).slice(0, 200), body: safeIssueText(body) + trusted };
  if ([title, body, out.title, out.body].some(automaticBlockIn)) throw new HttpsError("failed-precondition", AUTOMATIC_BLOCK_REFUSAL);
  return out;
}
