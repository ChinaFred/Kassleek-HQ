# ADR-005 — Moteur de combat officiel sur Cloud Run (banc de combats, jalon M1)

- **Statut** : accepté le 2026-12-11 (cadrage du banc de combats validé par l'éleveur) ; jalon M1 livré, en attente des rôles Google.
- **Complète** ADR-001 (Functions seul serveur) : les combats simulés tournent dans un job Cloud Run, lancé par une Function.

## Décision

HQ joue des combats complets avec le générateur officiel de Leek Wars
([leek-wars/leek-wars-generator](https://github.com/leek-wars/leek-wars-generator), licence MIT), dans un job Cloud Run
`kassleek-moteur` (région `us-central1`). Premier usage, M1 : une **sonde** réservée à l'administrateur (carte « Sonde du
moteur » de l'onglet Combats, en mode Test) joue 4 tâches × 10 combats (le poireau en miroir et contre `Test_Offensif` et `Test_Tank`
du dépôt d'IA) au commit en ligne, et affiche ses mesures. Les campagnes (M3 et après) reprendront la même chaîne.

## Séparation

- Le moteur est un **programme séparé**, dossier `moteur/` (Dockerfile, lanceur Java `lanceur/`, script `entree.sh`) : rien
  sous `lib/` ni `functions/` ne l'importe. Le générateur n'est pas copié : le Dockerfile le clone au commit épinglé
  (`789c534`, sous-module `leekscript` `7fc9c72` vérifié), Gradle et l'isolat GraalJS sont vérifiés par sha256, l'image de
  base est épinglée par empreinte.
- Workflow à part, « Moteur de combat » (`.github/workflows/moteur.yml`, groupe de concurrence `moteur`), sur `main` quand
  `moteur/**`, `storage.rules` ou lui-même change, ou à la main : « Déploiement Firebase » ne sait rien du moteur. Job `image` :
  construit l'image **avant** toute connexion à Google (code tiers sans secret), la pousse dans Artifact Registry
  (`us-central1-docker.pkg.dev/leekwars-ais-prod/moteur/moteur`, 2 images gardées), met à jour le job, puis accorde au compte
  des Functions « Développeur Cloud Run » **sur ce job seulement**. Job `regles-storage` : déploie `storage.rules` à chacun
  de ses changements (`firebase-tools` épinglé).

## Chaîne

1. `runEngineProbe({leekId})` (administrateur, `requireAdmin`) : verrou global (une sonde à la fois) et plafond de 5 sondes par
   jour en transaction, **avant** tout appel facturé. Lit le commit en ligne du compte du poireau (`publications`), son arbre et
   ses blobs avec le jeton GitHub déjà chiffré (`src/**/*.ts` hors `_oldLeekScript`, plus `DEPLOYED.ts`), le build du poireau
   dans son dernier combat solo rangé (`fightRaw`), et prépare l'entrée `moteur-sonde/1`.
2. Entrée rangée dans Cloud Storage (`moteur/sondes/{id}/entree.json.gz`) ; adresses signées v4 propres à la sonde, 90 min :
   lecture de l'entrée, écriture d'un résultat par tâche, bornée par l'en-tête signé `x-goog-content-length-range: 0,200000`
   (envoyé par le lanceur). Exécution lancée par l'API Cloud Run v2 (`jobs.run`, surcharges : `ENTREE`, 4 tâches, 3600 s),
   jeton du compte de service des Functions (aucune dépendance npm ajoutée).
   - Refus net (4xx) : sonde en échec, place du jour rendue, verrou levé.
   - Lancement incertain (délai de 20 s dépassé, réseau, 5xx) : place gardée, verrou laissé (il expire seul, 85 min) ; les
     exécutions du job créées depuis le lancement sont cherchées (`executions.list`) et annulées, sinon un suivi les cherche
     pendant 15 min.
   - Échec après le lancement (nom d'exécution refusé, document non écrit, suivi non mis en file) : exécution annulée ; le
     verrou n'est levé que si l'annulation est confirmée, sinon l'exécution est cherchée comme ci-dessus.
3. Chaque tâche (une JVM, 2 vCPU, 4 Gio, aucun nouvel essai) joue ses 10 combats et réécrit son résultat après chaque combat.
4. `followEngineProbe` (Cloud Tasks, toutes les 30 s) lit l'exécution et les résultats, les valide (`checkTaskResult`) et les
   agrège dans `engineProbes/{id}` (lecture bornée à 200 000 octets). L'entrée (code des IA) est supprimée à la fin, et à tout
   échec. Au-delà de 75 min : exécution annulée (verrou gardé tant que l'annulation n'est pas confirmée). Une tâche Cloud
   Tasks déjà en file (relevé rejoué) compte comme mise en file.
5. Règle de cycle de vie du bucket : objets sous `moteur/sondes/` supprimés après 2 jours (résultats compris ; les mesures
   restent dans Firestore). Posée dans la console : la poser par le workflow remplacerait toute la configuration de cycle de
   vie du bucket et demanderait un rôle d'administration du stockage.

Plafonds écrits dans le code, jamais lus de l'appelant : 4 tâches, 10 combats par tâche, 60 min par tâche, 5 sondes par jour.

## Sécurité

- Le code d'IA est une entrée non fiable. Constaté dans le générateur au commit épinglé : un fichier `.ts` ne passe pas par
  la compilation Java de LeekScript (`EntityAI.build` : branche choisie par l'extension) ; il est transpilé en JavaScript
  (`TypeScriptTranspiler`, contextes sans accès à l'hôte) puis exécuté dans un contexte GraalJS de politique
  `SandboxPolicy.ISOLATED` (`PolyglotSandbox`) : moteur dans un isolat natif (tas séparé, **même processus** que le lanceur ;
  processus à part seulement en repli), sans accès natif, sans fils ni processus, fichiers en lecture seule limités aux sources
  du joueur, sans accès à l'hôte hors l'API de jeu exposée, plafonds de tas, d'instructions et de temps (5 s de temps réel
  par tour). Le `javac` du Dockerfile compile le lanceur ; le lanceur n'écrit que des fichiers `.ts`.
- Ce qui sépare une IA des adresses signées tenues par le lanceur (variable `ENTREE`, entrée lue dans le tas de la JVM avec les
  4 adresses d'écriture) : seulement ce bac à sable GraalVM. Une évasion donnerait le processus, donc ces adresses et le réseau
  sortant, qui n'est pas filtré. Conteneur sans secret, utilisateur sans droits, compte d'exécution `moteur-job` **sans aucun
  rôle** : au pire, lecture de l'entrée de la sonde et écriture de ses 4 résultats pendant 90 min. Acceptable en M1 (code de
  l'administrateur seul) ; avant d'ouvrir aux membres (M5) : une entrée et une adresse par tâche, sortie réseau fermée.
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

1. API et services › Bibliothèque : activer « Cloud Run Admin API », « Artifact Registry API » et « IAM Service Account
   Credentials API » (le workflow essaie, mais son compte n'en a peut-être pas le droit).
2. IAM, compte de service du workflow (celui de la clé `FIREBASE_SERVICE_ACCOUNT`) : rôles « Administrateur Artifact
   Registry » et « Administrateur Cloud Run » (ce dernier lui permet de poser le droit des Functions sur le job).
3. IAM › Comptes de service : créer `moteur-job` (`moteur-job@leekwars-ais-prod.iam.gserviceaccount.com`), **sans rôle**.
4. Compte de service des Functions (compte par défaut de Compute Engine, `<numéro du projet>-compute@developer.gserviceaccount.com`),
   sur lui-même : « Créateur de jetons du compte de service » (signature des adresses). Rien sur le projet : « Développeur
   Cloud Run » est posé par le workflow sur le job seul.
5. Firebase › Storage : activer le bucket par défaut (`leekwars-ais-prod.firebasestorage.app`) **en mode production** (jamais
   en mode test : il ouvrirait le bucket à tous pendant 30 jours).
6. Cloud Storage › bucket `leekwars-ais-prod.firebasestorage.app` › Cycle de vie : règle « Supprimer l'objet », âge 2 jours,
   préfixe `moteur/sondes/`.
7. Lancer à la main le workflow « Moteur de combat ». Facultatif : budget « moteur » (Cloud Run, Artifact Registry), alertes
   50/90/100 %.

Compte de service dédié aux deux Functions de la sonde (option `serviceAccount`) : écarté en M1, il demanderait plus d'actions
dans la console (création, accès à Firestore, aux deux secrets, à Cloud Tasks et au bucket, droit du workflow à s'en servir)
qu'il n'en évite. À reprendre en M5, avec l'ouverture aux membres.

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
