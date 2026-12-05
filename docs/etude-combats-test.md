# Étude : combats de test depuis l'app

Statut : séries contre les robots livrées (`jalons.md`, « Combats de test ») ; poireaux de test et comparaisons à faire. Sources : front officiel (`src/component/editor/editor-test.vue`, `editor.vue`),
mesures du 2026-12-04 dans la session Leekwars-AIs (note de mémoire « chronométrer par combat de test »).

## Réponse courte

Oui. Les combats de test passent par l'API du site avec la **session du fermier**, que les Functions ouvrent déjà
(`lwAuth`). Le résultat se lit par `fight/get/{id}` (public), les journaux de l'IA par `fight/get-logs/{id}` (session).

## Services

| Service | Rôle | Session |
|---|---|---|
| `test-scenario/get-all` | scénarios du fermier | oui |
| `test-scenario/new {name}`, `update {id, data}`, `delete {id}` | créer, régler (`type`, `map`, `seed`, `max_turns`, `ai`), supprimer | oui |
| `test-scenario/add-leek {scenario_id, leek, team, ai}`, `delete-leek` | placer un poireau (réel, de test ou bot) dans un camp, avec l'IA qu'il joue | oui |
| `test-leek/new {name}`, `update {id, data}`, `delete` | poireau de test : niveau, caractéristiques, armes et puces **libres** | oui |
| `test-map/new`, `update`, `delete` | carte (obstacles, positions) | oui |
| `ai/test-scenario {scenario_id, ai_id}` | lance le combat, renvoie `fight` (id) | oui |
| `fight/get/{id}` | résultat et `data.actions` (indicateurs J8) | non |

`scenario_id: 0` = scénario par défaut de l'éditeur (premier poireau contre le bot `/lambda`, IA = fichier `ai_id`).
Bots fournis : Domingo (force), Betalpha, Tisma (sagesse), Guj (vie), Hachess, Rex, niveau 150.

## Contraintes mesurées

- Combat généré à la demande en 3 à 5 s ; les tests d'un fermier passent l'un après l'autre ; 5 requêtes/s au plus.
- Absents de l'historique du fermier : l'app doit garder l'id de chaque combat lancé (Garden ne les archive pas).
- `seed` fixe le hasard : deux combats au même `seed` ne diffèrent que par ce qu'on a changé.
- Non compté dans les combats du potager (à confirmer en direct).

## Ce que l'app en ferait

1. **Valider une recommandation sans rien dépenser** : copier le poireau en poireau de test, lui donner le capital
   et l'équipement proposés (J9), jouer N combats contre les mêmes adversaires et les mêmes `seed` que l'original,
   comparer taux de victoire et indicateurs J8. Achat (J10) et dépense de capital seulement après.
2. **Comparer deux versions d'IA** sur des scénarios fixes, avec les indicateurs J8, avant un déploiement.
3. **Série de régression** : un jeu de scénarios enregistré par poireau, rejoué à la demande.

## À vérifier en direct avant de coder

- Format exact de `test-leek/update` (`data` : niveau, stats, `weapons`, `chips` par template ou par item ?).
- Le niveau et les caractéristiques des bots (« 0 → 600 » laisse penser qu'ils suivent le niveau du scénario).
- Placer un poireau réel ou de test d'un autre compte suivi par l'app (chaque compte a sa session).
- Coût éventuel (combats, habs) et plafond quotidien des tests.

## Découpage proposé (jalon J13)

1. Lancer un test par défaut (poireau contre un bot choisi) depuis la fiche, résultat et indicateurs J8.
2. Séries : N combats, `seed` fixes, tableau comparatif.
3. Poireau de test « avec la recommandation » (dépend de J9).
