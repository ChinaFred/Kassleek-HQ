# Étude du besoin (2026-12-03)

Relecture de la spec point par point, confrontée à ce que l'API Leek Wars permet réellement
(`/api/service/get-all`, 378 services, chacun avec ses paramètres et son mode d'authentification),
aux scripts garden et aux données archivées de `leekwars-ais`. Les choix en attente sont en fin de document.

## Ce qui existe déjà

- **Comptes** : 2 fermiers. Kassbi (98285, poireaux Kassbi niv. 77 et Poireautecteur niv. 29, pas d'équipe
  Leek Wars) et Kassbinette (17875, GrosPoivreau niv. 122, AIcoleek niv. 80, PsyKeDiLeek niv. 30, équipe
  « Poivreau en tout genre »).
- **Secrets GitHub de `leekwars-ais`** : compte principal (`LEEKWARS_LOGIN`, `LEEKWARS_PASSWORD`, `LEEKWARS_API_KEY`)
  et comptes en plus (`LEEKWARS_ACCOUNTS`, JSON `[{login, password}]`). L'app en fait une seconde copie
  (identifiant + mot de passe saisis dans l'app, chiffrés dans Firestore).
- **Garden** : `push` (déploiement des IA sur chaque compte), `archive` (combats récents + `resume.md`), `export`.
  Lancés par les workflows `deploy-leek.yml` et `archive-leek.yml` (`workflow_dispatch`).
- **Données** : 984 combats archivés (`LWGarden/Data/fights/<id>/fight.json`, `logs.json`, `meta.json`),
  `publications.json` (67 publications : compte, commit, date, message → version d'IA).
- **Code des IA** : une IA par poireau (`src/Main/<Poireau>_Book.ts`), configurée par un `LeekProfile` (poids des
  plans : attaque, mise à mort, défense, bouclier, soins, progrès, survie). Répliques dans `src/Toolbox/Speeches.ts`,
  choisies par le NOM du poireau.

## Ce que permet l'API Leek Wars

| Besoin | Service | Authentification |
|---|---|---|
| Fermier, poireaux, caractéristiques, équipement porté | `farmer/get`, `leek/get` | aucune |
| Équipe Leek Wars | `team/get` | aucune |
| **Inventaire** (armes, puces, composants, potions, chapeaux) | `farmer/get-from-token` | session ou clé API |
| Équiper / déséquiper | `leek/add-weapon`, `leek/remove-weapon`, `leek/add-chip`, `leek/remove-chip`, `leek/add-component` | session ou clé API |
| Répartir le capital | `leek/spend-capital` | session ou clé API |
| Choisir l'IA d'un poireau | `leek/set-ai` | session ou clé API |
| Adversaires proposés | `garden/get-leek-opponents`, `get-farmer-opponents`, `get-composition-opponents` | session ou clé API |
| Lancer des combats | `garden/start-solo-fight`, `start-farmer-fight`, `start-team-fight` (+ `-batch`, `-challenge`) | session ou clé API |
| Combats restants du jour | `farmer/get-from-token` → `fights` (28 aujourd'hui sur Kassbi) | session |
| Résultat d'un combat | `fight/get` | aucune |
| Logs de l'IA d'un combat | `fight/get-logs` | session ou clé API |
| Historique | `history/get-farmer-history`, `get-leek-history` | session |
| Catalogue des items | `weapon/get-all`, `chip/get-all` | aucune |
| Recherche par nom | `ranking/search` | session |

Conséquences :
- **L'inventaire appartient au fermier**, pas à l'équipe Leek Wars. Les poireaux d'un même fermier puisent dans le
  même stock.
- `fight/get` donne pour chaque poireau, **au moment du combat**, ses caractéristiques et son équipement complet
  (`equipment.weapons`, `equipment.chips`, `equipment.components`, en ids d'objets ; correspondance par le champ
  `item` du catalogue). L'analyse multi-critères n'a donc pas besoin d'instantané : tout est dans le combat.
- Lancer, lire et équiper se fait directement depuis une Function avec la session du compte. Le workflow d'archive
  n'est pas nécessaire pour les combats lancés depuis l'app ; il reste la source de l'historique (984 combats).
- Le déploiement des IA reste un workflow (`deploy-leek.yml`) : il exécute garden en Python.

## Spec point par point

**A. Déploiement** — Function → `workflow_dispatch` de `deploy-leek.yml` dans `leekwars-ais`, puis suivi du run et
du tag `leek-*`. Secret : `GITHUB_TOKEN` (Actions).

**B. Effectifs et équipement**
- Poireaux regroupés par compte (fermier), avec l'équipe Leek Wars en étiquette quand elle existe (décision 1).
- Inventaire du fermier : session (mot de passe chiffré, déjà en place).
- Modification : `leek/add-*` / `remove-*`. Contraintes : niveau de l'item, emplacements (`max_weapons`,
  `max_chips`), quantité disponible dans l'inventaire. Tout item du jeu, sans liste figée.

**C. Combats** — choix du poireau (ou composition), liste des adversaires proposés, lancement unitaire ou par lot,
quota restant affiché avant, résultat lu par `fight/get`. Pas de rejeu.

**D. Statistiques**
- Par poireau : victoires / nuls / défaites, sur les combats stockés.
- Par version d'IA : version = dernière publication du compte avant la date du combat (`publications.json`).
  Score pondéré par l'écart de talent : talent AVANT le combat, dans `report.leeks1/2` (pas `leeks1/2`).
- Multi-critères : équipement, niveau, niveau adverse, type et contexte du combat, tous lus dans le combat.
- Échantillon affiché avec chaque chiffre ; combats de test (contexte 0) exclus par défaut.
- Décryptage Claude : sur une synthèse chiffrée, jamais sur des logs bruts ; plafond journalier.

**E. Recommandations** — équipement (applicable directement par B), capital (`leek/spend-capital`, applicable
directement), configuration (`LeekProfile` dans `src/Main/<Poireau>_Book.ts`) et répliques (`Speeches.ts`) : ces
deux dernières passent par une issue dans `leekwars-ais`, validée par l'éleveur.

## Pièges relevés

- Les noms des poireaux dans le code ne correspondent pas tous au jeu : `Alcoleek` / `AIcoleek`,
  `Psykedeleek` / `PsyKeDiLeek`. Les répliques sont choisies par nom : une issue sur les speechs doit nommer la
  constante du code, pas seulement le poireau du jeu.
- Les ids d'équipement d'un combat sont des ids d'objets (`item`), ceux de `leek/get` des gabarits (`template`).
- L'API espace les requêtes : garden attend un créneau entre deux appels ; la synchro fait de même (250 ms).

## Décisions

1. (2026-12-03) Poireaux et inventaire **regroupés par compte** (fermier) ; l'équipe Leek Wars s'affiche en
   étiquette quand elle existe.

## Choix en attente (une question à la fois)

Aucun pour J1.
