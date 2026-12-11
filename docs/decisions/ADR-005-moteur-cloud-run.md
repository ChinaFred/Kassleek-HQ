# ADR-005 — Moteur de combat officiel sur Cloud Run (banc de combats, jalon M1)

- **Statut** : accepté le 2026-12-11 (cadrage du banc de combats validé par l'éleveur) ; jalon M1 livré, en attente des rôles Google.
- **Complète** ADR-001 (Functions seul serveur) : les combats simulés tournent dans un job Cloud Run, lancé par une Function.

## Décision

HQ joue des combats complets avec le générateur officiel de Leek Wars
([leek-wars/leek-wars-generator](https://github.com/leek-wars/leek-wars-generator), licence MIT), dans un job Cloud Run
`kassleek-moteur` (région `us-central1`). Premier usage, M1 : une **sonde** réservée à l'administrateur (carte « Sonde du
moteur » de l'écran Déploiement) joue 4 tâches × 10 combats (le poireau en miroir et contre `Test_Offensif` et `Test_Tank`
du dépôt d'IA) au commit en ligne, et affiche ses mesures. Les campagnes (M3 et après) reprendront la même chaîne.

## Séparation

- Le moteur est un **programme séparé**, dossier `moteur/` (Dockerfile, lanceur Java `lanceur/`, script `entree.sh`) : rien
  sous `lib/` ni `functions/` ne l'importe. Le générateur n'est pas copié : le Dockerfile le clone au commit épinglé
  (`789c534`, sous-module `leekscript` `7fc9c72` vérifié), Gradle et l'isolat GraalJS sont vérifiés par sha256, l'image de
  base est épinglée par empreinte.
- Le job `moteur` du workflow « Déploiement Firebase » construit l'image **avant** toute connexion à Google (code tiers sans
  secret), la pousse dans Artifact Registry (`us-central1-docker.pkg.dev/leekwars-ais-prod/moteur/moteur`, 2 images gardées),
  met à jour le job, puis déploie `storage.rules`. Il ne tourne que si `moteur/` ou `storage.rules` change, ou à la main ;
  aucun autre job n'en dépend : son échec ne bloque ni l'app, ni les Functions, ni le lecteur (une exécution suivante du
  workflow attend toutefois sa fin, groupe de concurrence commun).

## Chaîne

1. `runEngineProbe({leekId})` (administrateur, `requireAdmin`) : verrou global (une sonde à la fois) et plafond de 5 sondes par
   jour en transaction, **avant** tout appel facturé. Lit le commit en ligne du compte du poireau (`publications`), son arbre et
   ses blobs avec le jeton GitHub déjà chiffré (`src/**/*.ts` hors `_oldLeekScript`, plus `DEPLOYED.ts`), le build du poireau
   dans son dernier combat solo rangé (`fightRaw`), et prépare l'entrée `moteur-sonde/1`.
2. Entrée rangée dans Cloud Storage (`moteur/sondes/{id}/entree.json.gz`) ; adresses signées v4 propres à la sonde, 90 min :
   lecture de l'entrée, écriture d'un résultat par tâche. Exécution lancée par l'API Cloud Run v2 (`jobs.run`, surcharges :
   `ENTREE`, 4 tâches, 3600 s), jeton du compte de service des Functions (aucune dépendance npm ajoutée).
3. Chaque tâche (une JVM, 2 vCPU, 4 Gio, aucun nouvel essai) joue ses 10 combats et réécrit son résultat après chaque combat.
4. `followEngineProbe` (Cloud Tasks, toutes les 30 s) lit l'exécution et les résultats, les valide (`checkTaskResult`) et les
   agrège dans `engineProbes/{id}` ; à la fin, l'entrée (code des IA) est supprimée. Au-delà de 75 min : exécution annulée.

Plafonds écrits dans le code, jamais lus de l'appelant : 4 tâches, 10 combats par tâche, 60 min par tâche, 5 sondes par jour.

## Sécurité

- Le code d'IA est une entrée non fiable : il tourne dans le bac à sable du générateur (isolat GraalJS, limite d'opérations,
  chien de garde de 5 s par tour), dans un conteneur sans secret, sous un utilisateur sans droits.
- Compte de service d'exécution `moteur-job` **sans aucun rôle** : une IA qui sortirait du bac à sable ne pourrait lire que
  l'entrée de sa sonde et écrire que ses résultats (adresses signées). Réseau sortant non bloqué (rien à exfiltrer en M1 : code
  de l'administrateur seul) ; sortie VPC sans NAT avant d'ouvrir aux membres (M5).
- Les résultats sont des entrées non fiables pour le serveur : format, tâche, clés prévues, types et longueurs vérifiés.
- `engineProbes` : lisible par l'administrateur propriétaire seulement, écrit par les Functions seules. Cloud Storage : aucun
  accès client (`storage.rules`).

## Mesures de M1

Combats rendus sur 40 ; durée d'un combat (médiane, max, hors premier combat de chaque tâche) ; transpilation à froid (le
lanceur transpile toutes les sources avant le premier combat, sous la clé du cache du générateur) ; mémoire max (pic du
processus et du conteneur) ; démarrage d'une tâche (lancement → script d'entrée) et de la JVM ; vCPU-secondes estimées
(durée × 2) ; coupures au temps (`too_much_ops`) ; même graine deux fois → même résultat (premier combat des tâches 0 et 2,
et 1 et 3 : vainqueur, tours, empreinte des actions ; « non » dès qu'une paire diffère).

Essai local du 2026-12-11 (hors Cloud Run : JDK 25, code de Kassbi au commit `5060ce5`, 136 fichiers ; tâches 0 et 2 en
parallèle, 2 cœurs chacune) : 20 combats rendus sur 20, durée d'un combat médiane 154 s, max 431 s ; tâches de 1655 s et
1827 s, d'où 60 min par tâche ; transpilation 32 s, sans échec. Pic RSS 5,1 à 5,7 Go sans plafond (tas à 75 % de la
machine), 3,3 Go dans un conteneur plafonné à 4 Go sur 3 combats. Même graine : 4 rejeux d'un même combat identiques sans
coupure ; le jumeau rejoué par la tâche 2 a subi une coupure à froid (64 tours, nul, au lieu de 11 tours, victoire) : sous
charge, le chien de garde au temps du moteur rend un combat non reproductible, et la sonde l'affiche.

## Actions de l'éleveur (console Google, projet `leekwars-ais-prod`)

1. IAM, compte de service du workflow (celui de la clé `FIREBASE_SERVICE_ACCOUNT`) : rôles « Administrateur Artifact
   Registry » et « Administrateur Cloud Run ».
2. IAM › Comptes de service : créer `moteur-job` (`moteur-job@leekwars-ais-prod.iam.gserviceaccount.com`), **sans rôle**.
3. Compte de service des Functions (compte par défaut de Compute Engine, `<numéro du projet>-compute@developer.gserviceaccount.com`) :
   rôle « Développeur Cloud Run » sur le projet ; sur `moteur-job`, « Utilisateur du compte de service » ; sur lui-même,
   « Créateur de jetons du compte de service » (signature des adresses).
4. Firebase › Storage : activer le bucket par défaut (`leekwars-ais-prod.firebasestorage.app`) s'il ne l'est pas.
5. Relancer le workflow « Déploiement Firebase » à la main. Facultatif : budget « moteur » (Cloud Run, Artifact Registry),
   alertes 50/90/100 %.

## Licences

Générateur et LeekScript : MIT (Dawyde & Pilow). L'image contient aussi, d'après `THIRD-PARTY-NOTICES.md` du générateur
(copié dans l'image avec sa `LICENSE`) : GraalVM Polyglot/Truffle et l'isolat `leek-wars-graal-isolate` (GraalJS, GraalPy)
sous UPL-1.0, son runtime Substrate VM et le JDK Temurin sous GPL-2.0 avec exception Classpath, TypeScript et Jackson sous
Apache-2.0. Image privée (Artifact Registry), jamais redistribuée : aucune obligation de fournir les sources ; à revoir si
elle devait l'être. La licence du dépôt de l'isolat lui-même n'a pas pu être lue (accès refusé le 2026-12-11) : seule la
notice du générateur fait foi ici.

## Ce qui casse si le générateur évolue

Rien tant que le commit épinglé ne bouge pas. Le déplacer peut changer les tables (armes, puces, composants), le format de
`Scenario`/`Outcome` lu par `lanceur/` ou l'API Java (`Generator.runScenario`, `LocalTrophyManager`,
`TypeScriptTranspiler.transpile` et sa clé de cache, le chemin relatif) : reconstruire, rejouer la sonde et comparer ses mesures.
