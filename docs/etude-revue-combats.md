# Étude : revue des combats et tickets (J12)

Source : méthode décrite le 2026-12-04 par la session du dépôt Leekwars-AIs (orchestration du plan de bataille),
validée par l'éleveur. Rien n'est codé.

## Données

- Indispensables : `fight/get` (actions, caractéristiques, talent avant combat dans `report.leeks1/2`),
  `fight/get-logs` (session : lignes de décision de l'IA par tour, `[History]`, `[Book] chosen`, `[Threat]`,
  `COUPURE [origine]`), et la correspondance combat → version publiée.
- Les journaux sont lourds (~400 000 lignes de JSON pour 30 combats) : jamais envoyés bruts à Claude. Le serveur
  calcule les agrégats et signale les tours ; Claude ne lit que ces tours.
- Combats d'équipe et bulbes : attribution des dégâts difficile. Le format du journal évolue avec l'IA.

## Méthode

1. Regrouper par version.
2. Verdict : victoires observées − attendues (Elo sur les talents avant combat), par version et par adversaire,
   avec la probabilité que le hasard l'explique. À 30-40 combats, le verdict courant est « reste en ligne ».
3. Indicateurs fixés à l'avance par ticket, avec leur valeur de référence (ex. nuls où l'ennemi finit sous 30 %
   de PV ; défaites après le tour 55 ; tours en plan de secours ; coupures de recherche).
4. Ressources : tours sans action payante, PT et PM inutilisés, pic d'opérations, à longueur de combat égale.
5. Lecture des défaites et combats anormaux : ce que l'IA a vu (journal) face à ce qui s'est passé (actions).
6. Au plus 3 failles, classées par points perdus ; alternative toujours par le score du planificateur (pas de
   seuil à côté) ; chaque chiffre étiqueté mesuré, déduit ou supposé.

## Ticket (issue dans le dépôt d'IA)

- En-tête : titre, couloir, priorité, modèle et niveau de réflexion conseillés, taille S/M/L, dépendances.
- « Ce qui est établi » : faits mesurés avec leur source (combat, tour, ligne de journal), emplacements de code
  vérifiés ; ce qui n'est pas relu est écrit « à relire ».
- « Travail demandé » : mesurer d'abord ; tests qui échouent avant le changement (combat et tour archivés) et un
  test de garde ; changement générique sur les objets ; garde de budget d'opérations ; ligne de journal ; documents.
- « Commits attendus », « Hors périmètre », « Critères de fin » (indicateurs en combat avec la valeur de référence
  de la dernière version), « À trancher par l'éleveur ».
- Ticket de profil (poids d'un `*_Book.ts`) : même circuit ; les valeurs sont fixées dans le ticket, le banc de
  rejeu du dépôt juge les tours changés.

## Modèle conseillé (usage du dépôt, ~100 fiches, pas une mesure)

Revue (lecture) : Opus, réflexion élevée. Ticket qui change le score : Opus xhigh. Correctif localisé : Sonnet
high. Édition d'un profil aux valeurs fixées : Sonnet high.

## Conséquences pour l'app

- J8 calcule les indicateurs « actions » par combat ; J12 ajoute les journaux (session) réduits côté serveur aux
  tours signalés et compteurs (coupures, plan de secours), et le verdict Elo par version.
- Chaque ticket créé garde ses indicateurs et leur référence ; la revue suivante les recalcule.
