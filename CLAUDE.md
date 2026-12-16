# Kass'leek HQ

App Flutter/Dart de pilotage multi-comptes Leek Wars : déploiement des IA, équipement, combats, statistiques,
recommandations par IA. Pas de rejeu écrit par HQ : un combat s'affiche par le lecteur officiel de Leek Wars, programme séparé sous GPL v3 dans `lecteur/` (jamais importé par l'app), servi par un second site Hosting (ADR-004). Les combats simulés sont joués par le moteur officiel, programme séparé dans `moteur/` (jamais importé), sur un job Cloud Run (ADR-005). Réponses en français.

## Plateformes et pile

Mobile et web (pas de desktop). Firebase : Firestore, Auth Google, Functions (TypeScript), Hosting.
Les scripts garden et les appels Claude tournent côté serveur. Détail : `docs/decisions/ADR-001-infrastructure.md`.
Secrets : jamais dans l'app ni dans Git ; jamais demandés dans le chat. Exceptions : chaque utilisateur saisit sa clé
API Claude et le jeton GitHub de son dépôt d'IA dans l'app, qui les envoie au serveur sans les garder ; ils sont chiffrés
côté serveur et jamais renvoyés. Manuel du dépôt d'IA : `docs/manuel-depot-ia.md`.

## Séparation des dépôts

- Ici : uniquement le code de l'app, plus le lecteur de combat `lecteur/` (programme séparé, ADR-004) et l'image du moteur
  de combat `moteur/` (programme séparé : générateur officiel cloné au build, lanceur et script d'entrée ; ADR-005).
- Hors de ce dépôt : sources des IA (`leekwars-ais`, ou le dépôt d'IA choisi par chaque utilisateur) et scripts garden
  (Python), appelés par l'app.

## Orchestration (la session principale)

Les sous-agents ne lancent pas d'autres agents : la session principale enchaîne, le plus court circuit d'abord.

| Besoin | Agent |
|---|---|
| Cadrer une demande ambiguë ou analyser des combats | `analyste` |
| Décider des recommandations (équipement, profil, config, speechs) ou juger une IA, puis ouvrir les issues | `stratege` |
| Concevoir un écran (avant) ou relire un écran (après) | `ux-designer` |
| Écrire ou corriger le code | `developpeur` |
| Revue avant commit si secrets, scripts, entrées externes, appels facturés | `securite` |

- Petit changement clair : `developpeur` seul. Fonctionnalité nouvelle : `analyste`, validation, `ux-designer` si un écran change, `developpeur`.
- Le `stratege` ne modifie aucun fichier : il propose une issue par recommandation (3 au plus), puis la crée dans `ChinaFred/leekwars-ais` après ton « oui ».
  L'implémentation se fait là-bas, pas ici.
- `securite` ne passe que si le diff touche son périmètre. Les sous-agents ne commitent pas : la session principale le fait.
- Une question appelle une réponse, pas une modification de fichier.

## Architecture légère

```
lib/
  core/       accès aux Functions, journalisation des erreurs
  features/   un dossier par fonctionnalité (equipe, combats, stats, optimisation, deploiement, reglages)
functions/    Cloud Functions : Leek Wars, GitHub Actions, Claude
```

Pas de couche supplémentaire sans besoin établi. État : aucun paquet. `StreamBuilder` sur Firestore pour les
données, `ValueNotifier` pour les choix locaux (compte actif, filtres). Riverpod seulement sur besoin établi.

## Commandes

- `dart format .` · `flutter analyze` · `flutter test`

## Règles

- Tests : seulement s'ils font gagner du temps. En priorité, une vérification contre l'API réelle (script Node
  ponctuel dans le brouillon de session) avant de demander à l'utilisateur de tester ; tests unitaires seulement
  pour la logique de calcul (stats, analyse).
- Grande autonomie : étudier, coder, vérifier, déployer, puis rendre compte. Ne revenir vers l'utilisateur que pour
  une décision qui lui revient ou une action qu'il est seul à pouvoir faire (console Google, secrets, test connecté).
- Autonomie : la session principale commite et pousse sans demander, dès que `flutter analyze` (et `npm run build`
  dans `functions/` si touché) passe. Elle avance seule de jalon en jalon (`docs/jalons.md`) et ne pose une
  question que si un choix ne peut pas se trancher par un défaut raisonnable.
- Documentation dans le même commit que le code. Un changement d'écran, de Function, de plafond, de format ou du moteur met à
  jour ce qui le décrit : `docs/jalons.md` (ce que fait l'app, statut des jalons), l'ADR concerné (`docs/decisions/`),
  `moteur/README.md`, ce fichier si la structure change. Quand tu retires ou renommes un écran, un bouton ou une Function,
  cherche son nom dans `docs/`, `moteur/README.md` et ici (`grep -rn`), et corrige chaque mention. Le message de fin de tâche
  dit quels documents ont été mis à jour, ou « aucune doc concernée ».
- La doc dit ce qui est en place maintenant, pas comment on y est arrivé. Quand un comportement change, réécris le passage qui
  le décrit au lieu d'ajouter un « correctif du … » dessous ; ce qui est remplacé disparaît. Aucun renvoi à une PR, à un
  commit, à une version ni à une mesure : l'histoire est dans `git log`. Seule exception : le statut daté d'un jalon et la
  date d'une décision dans un ADR.
- Français clair, simple et explicite, pour quelqu'un qui n'a pas le code sous les yeux : des phrases complètes (un sujet, un
  verbe, une idée), pas de style télégraphique ; dis d'abord ce que voit ou obtient l'utilisateur, le nom du code vient
  ensuite entre parenthèses ; explique un terme du projet là où il apparaît. Si une phrase demande de connaître l'histoire
  du code pour être comprise, réécris-la.
- Restent sur demande : supprimer des données, toucher aux secrets, actions dans `leekwars-ais` (issues comprises).
