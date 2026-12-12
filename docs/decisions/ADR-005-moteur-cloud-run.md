# ADR-005 — Moteur de combat officiel sur Cloud Run (banc de combats, jalon M1)

- **Statut** : accepté le 2026-12-11 (cadrage du banc de combats validé par l'éleveur) ; M1 à M4 livrés, moteur joué sur Cloud Run depuis le 2026-12-11.
- **Complète** ADR-001 (Functions seul serveur) : les combats simulés tournent dans un job Cloud Run, lancé par une Function.

## Décision

HQ joue des combats complets avec le générateur officiel de Leek Wars
([leek-wars/leek-wars-generator](https://github.com/leek-wars/leek-wars-generator), licence MIT), dans un job Cloud Run
`kassleek-moteur` (région `us-central1`). Premier usage, M1 : une **sonde** réservée à l'administrateur joue 8 tâches × 5
combats (le poireau en miroir et contre `Test_Offensif` et `Test_Tank` du dépôt d'IA) au commit en ligne, et range ses mesures.
Contrôle (M2), comparaison des builds (M3) et tournoi d'archétypes (M4) reprennent la même chaîne.

À l'écran (Combats → Sensibilité, `lib/features/combats/tournoi_moteur.dart`), seul le tournoi se lance : la carte « Sonde du
moteur » et ses boutons ont été retirés le 2026-12-12. Les modes `sonde`, `controle` et `builds` de `runEngineProbe` restent
côté serveur, sans bouton ; leurs résultats se lisent par l'export `?probes=1`. Là où ce document dit « la carte » pour la
sonde, lire « les mesures rangées dans `engineProbes/{id}` ».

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

1. `runEngineProbe({leekId})` (administrateur, `requireAdmin`) : verrou global (une sonde à la fois) et plafond de 10 lancements par
   jour en transaction, **avant** tout appel facturé. Lit le commit en ligne du compte du poireau (`publications`), son arbre et
   ses blobs avec le jeton GitHub déjà chiffré (`src/**/*.ts` hors `_oldLeekScript`, plus `DEPLOYED.ts`), le build du poireau
   dans son dernier combat solo rangé (`fightRaw`), et prépare l'entrée `moteur-sonde/1`.
2. Entrée rangée dans Cloud Storage (`moteur/sondes/{id}/entree.json.gz`) ; adresses signées v4 propres à la sonde, 90 min :
   lecture de l'entrée, écriture d'un résultat par tâche, bornée par l'en-tête signé `x-goog-content-length-range: 0,200000`
   (envoyé par le lanceur). Exécution lancée par l'API Cloud Run v2 (`jobs.run`, surcharges : `ENTREE`, 8 tâches, 3600 s),
   jeton du compte de service des Functions (aucune dépendance npm ajoutée).
   - Refus net (4xx) : sonde en échec, place du jour rendue, verrou levé.
   - Lancement incertain (délai de 20 s dépassé, réseau, 5xx) : place gardée, verrou laissé (il expire seul, 85 min) ; les
     exécutions du job créées depuis le lancement sont cherchées (`executions.list`) et annulées, sinon un suivi les cherche
     pendant 15 min.
   - Échec après le lancement (nom d'exécution refusé, document non écrit, suivi non mis en file) : exécution annulée ; le
     verrou n'est levé que si l'annulation est confirmée, sinon l'exécution est cherchée comme ci-dessus.
3. Chaque tâche (une JVM, 2 vCPU, 8 Gio depuis la sonde du 2026-12-11 dont les 4 tâches de 4 Gio ont échoué vers 27 min à 3 566 Mo, aucun nouvel essai) joue ses 5 combats et réécrit son résultat après chaque combat (avec les PV finaux de chaque camp). Elle ne lance plus de combat quand le plus long déjà joué (10 min à défaut) ne tient plus dans son budget de 55 min : elle finit proprement et compte les combats non joués.
4. `followEngineProbe` (Cloud Tasks, toutes les 30 s) lit l'exécution et les résultats, les valide (`checkTaskResult`) et les
   agrège dans `engineProbes/{id}` (lecture bornée à 200 000 octets). L'entrée (code des IA) est supprimée à la fin, et à tout
   échec. Au-delà de 75 min : exécution annulée (verrou gardé tant que l'annulation n'est pas confirmée). Une tâche Cloud
   Tasks déjà en file (relevé rejoué) compte comme mise en file.
5. Règle de cycle de vie du bucket : objets sous `moteur/sondes/` supprimés après 2 jours (résultats compris ; les mesures
   restent dans Firestore). Posée dans la console : la poser par le workflow remplacerait toute la configuration de cycle de
   vie du bucket et demanderait un rôle d'administration du stockage.

Plafonds écrits dans le code, jamais lus de l'appelant : 8 tâches, 5 combats par tâche, 60 min par tâche, 10 lancements par jour (tous modes ; les tournois gardent en plus leur plafond de 1 200 combats par jour).

## Sécurité

- Le code d'IA est une entrée non fiable. Constaté dans le générateur au commit épinglé : un fichier `.ts` ne passe pas par
  la compilation Java de LeekScript (`EntityAI.build` : branche choisie par l'extension) ; il est transpilé en JavaScript
  (`TypeScriptTranspiler`, contextes sans accès à l'hôte) puis exécuté dans un contexte GraalJS de politique
  `SandboxPolicy.ISOLATED` (`PolyglotSandbox`) : moteur dans un isolat natif (tas séparé, **même processus** que le lanceur ;
  processus à part seulement en repli), sans accès natif, sans fils ni processus, fichiers en lecture seule limités aux sources
  du joueur, sans accès à l'hôte hors l'API de jeu exposée, plafonds de tas, d'instructions et de temps (5 s de temps réel
  par tour en production, 60 s dans notre image : voir « Horloge du moteur »). Le `javac` du Dockerfile compile le lanceur ;
  le lanceur n'écrit que des fichiers `.ts`.
- Ce qui sépare une IA des adresses signées tenues par le lanceur (variable `ENTREE`, entrée lue dans le tas de la JVM avec les
  4 adresses d'écriture) : seulement ce bac à sable GraalVM. Une évasion donnerait le processus, donc ces adresses et le réseau
  sortant, qui n'est pas filtré. Conteneur sans secret, utilisateur sans droits, compte d'exécution `moteur-job` **sans aucun
  rôle** : au pire, lecture de l'entrée de la sonde et écriture de ses 4 résultats pendant 90 min. Acceptable en M1 (code de
  l'administrateur seul) ; avant d'ouvrir aux membres (M5) : une entrée et une adresse par tâche, sortie réseau fermée.
- Les résultats sont des entrées non fiables pour le serveur : format, tâche, clés prévues, types et longueurs vérifiés.
- `engineProbes` : lisible par l'administrateur propriétaire seulement, écrit par les Functions seules. Cloud Storage : aucun
  accès client (`storage.rules`).

## Horloge du moteur : écart assumé avec la production

Sur le site, seul le budget d'opérations borne un tour. Le générateur ajoute des échéances de **temps réel**, calibrées pour
ses serveurs : sur une machine plus lente ou chargée, elles coupent des tours que le site aurait joués, sous la même erreur
`too_much_ops` qu'un dépassement d'opérations, et le combat n'est plus ni fidèle ni reproductible (première sonde sur Cloud
Run : 10 coupures dans 4 combats, jumeaux différents). Limites relevées au commit épinglé (`src/main/java/com/leekwars/generator/polyglot/`) :

| Limite | Production | Effet | Image HQ |
|---|---|---|---|
| Chien de garde du tour (`PolyglotEntityAI.java:94`, `onWallClockTimeout` l. 2144) | 5 s | tour interrompu, contexte fermé (état de l'IA perdu), `too_much_ops` ; IA neutralisée pour le combat au 3e (l. 100) | 60 s |
| Temps bloqué (attente sans calcul, l. 117 et 137, `chargeIdleTime`) | 100 ms par tour, 15 s par combat | IA neutralisée, `too_much_ops` | 1 h par combat |
| Calcul natif inexpliqué (temps CPU non payé par les opérations, 250 ns par opération, l. 146, 148, 174) | 15 s par combat | IA neutralisée, `too_much_ops` | 1 h par combat |
| Transpilation TypeScript (`TypeScriptTranspiler.java:128`) | 5 s par fichier | IA invalide pour le combat | 60 s |

Aucune n'est réglable sans toucher au générateur : constantes, et les deux mutateurs publics (`setTurnWallClockLimitMs`,
`setUnexplainedFightBudgetNanos`) visent une IA que le générateur crée lui-même ; le scénario n'a aucun champ de temps.
Inchangés : report du chien de garde pour le GC de l'isolat (50 % de la limite, suit la nouvelle limite), préchargement des
imports TS (5 s, coût seulement), grâce de l'interruption (2 s, `PolyglotSandbox.java:858`), `sandbox.MaxCPUTime` (10 min de
CPU par tour, l. 201), terme d'opérations synthétique de repli (garde l'échéance de production), limites de la console et du
compilateur LeekScript (inutilisées : nos sources sont en `.ts`).

Correctif `moteur/generateur-horloge.patch`, appliqué par le Dockerfile au commit épinglé (`git apply --check` : le build
échoue s'il ne s'applique plus) : ces quatre échéances se lisent dans l'environnement (`POLYGLOT_TURN_WALL_CLOCK_MS`,
`POLYGLOT_TIME_FIGHT_BUDGET_MS`, `POLYGLOT_TS_TRANSPILE_TIMEOUT_MS`), défauts de production ; `entree.sh` pose 60 s, 1 h, 60 s.
Le correctif compte aussi les coupures dues au temps (`PolyglotEntityAI.clockCuts()`), que le lanceur sépare des dépassements
d'opérations (`coupures` et `coupuresHorloge` par combat, erreurs hors coupures, tour d'IA le plus long) ; la carte affiche
les deux. Budget d'opérations, règles, plafonds de mémoire et de pile : inchangés.

Garde-fou contre une IA qui bloque sans compter d'opérations (calcul natif, attente) : le chien de garde reste armé à 60 s
par tour, l'IA est neutralisée au 3e dépassement (au plus 3 min par IA et par combat), puis le délai de 60 min de la tâche.
Une coupure à l'horloge n'est plus un défaut de vitesse du banc mais une IA pathologique : la carte la signale en rouge.

## Mesures de M1

Combats rendus sur 40 ; durée d'un combat (médiane, max, hors premier combat de chaque tâche) ; transpilation à froid (le
lanceur transpile toutes les sources avant le premier combat, sous la clé du cache du générateur) ; mémoire max (pic du
processus et du conteneur) ; démarrage d'une tâche (lancement → script d'entrée) et de la JVM ; vCPU-secondes estimées
(durée × 2) ; coupures au budget d'opérations et à l'horloge, tour d'IA le plus long ; même graine deux fois → même
résultat (premier combat des tâches 0 et 2, et 1 et 3 : vainqueur, tours, empreinte des actions ; « non » dès qu'une paire
diffère).

Essai local du 2026-12-11 (hors Cloud Run : JDK 25, code de Kassbi au commit `5060ce5`, 136 fichiers ; tâches 0 et 2 en
parallèle, 2 cœurs chacune) : 20 combats rendus sur 20, durée d'un combat médiane 154 s, max 431 s ; tâches de 1655 s et
1827 s, d'où 60 min par tâche ; transpilation 32 s, sans échec. Pic RSS 5,1 à 5,7 Go sans plafond (tas à 75 % de la
machine), 3,3 Go dans un conteneur plafonné à 4 Go sur 3 combats. Même graine : 4 rejeux d'un même combat identiques sans
coupure ; le jumeau rejoué par la tâche 2 a subi une coupure à froid (64 tours, nul, au lieu de 11 tours, victoire) : sous
charge, le chien de garde au temps du moteur rend un combat non reproductible, et la sonde l'affiche.

Essai du correctif de l'horloge (2026-12-11, local, 3 combats de Kassbi par tâche, premier à froid) : à l'horloge de
production, 3 JVM sur 2 cœurs coupent les 9 combats (38 coupures à l'horloge, aucune au budget d'opérations, IA neutralisées,
tous différents de la référence) ; horloge relâchée, 0 coupure dans 21 combats (seule, sous charge, 1 cœur, image Docker à 2
puis 1 vCPU) et chaque combat identique à la référence (empreinte des actions, opérations). Tour d'IA le plus long : 5,3 s
seule, 16,2 s sous charge (garde-fou à 60 s). Tâche sous charge : 553 à 561 s au lieu de 675 à 1160 s. Image à 1 vCPU contre
2 : tâche 383 s contre 209 s, pic RSS 2,3 contre 2,6 Go ; 1 vCPU écarté (tâche de 10 combats au-delà des 60 min).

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
Le correctif de l'horloge doit être refait sur le nouveau commit (le build le refuse sinon) : relire alors toutes les
échéances de temps réel du générateur (`nanoTime`, `currentTimeMillis`, `scheduleDeadline`), une nouvelle pouvant s'ajouter
sans casser le build ; la sonde la montrerait en coupures à l'horloge.

## Contrôle de la campagne (M2, 2026-12-12)

`runEngineProbe({leekId, mode: "controle"})` réutilise toute la sonde (verrou, plafond du jour, tâches, suivi) avec un autre
plan : le profil en ligne contre son miroir et contre `Test_Soigneur`, puis une variante de profil rejouée aux mêmes graines.
La variante est une copie du livre générée par la Function (`variantSource`) : seul un poids déjà déclaré dans
`new LeekProfile({...})` change, vers un niveau nommé de `WeightLevels.ts` du même commit ; aucun texte venu de l'appelant
n'entre dans le code joué. L'appelant ne choisit que le poireau et le mode.

## Tournoi d'archétypes (M4, 2026-12-12)

But : savoir quel profil et quel build conviennent à quelle situation, sans dépendre d'un poireau. Chaque candidat (un build
× un profil) joue chaque adversaire (un build et un profil) sur les mêmes graines, camp alterné par graine. Tout se règle à
l'écran : c'est la seule entrée du moteur qui vient de l'appelant, validée et bornée par `tournamentConfig`
(`functions/src/tournament.ts`). Un profil devient une IA `Banc/Profil_<i>.ts`, copie de `Tests/Test_Equilibre.ts` dont les
neuf poids prennent des niveaux nommés de `WeightLevels.ts` du commit (`variantSource`) : aucun texte libre n'entre dans le
code. IA jouée : commit en ligne le plus récent. Plafonds : 1 000 combats par tournoi, 1 200 par jour, 5 combats par tâche
(mémoire), 8 tâches de front (`--parallelism 8` du job : invariant du plafond de dépense), délai de 60 min par vague de 8
tâches plus 15 min, 11 h au plus (adresses signées : 30 min de plus). Le suivi ne relit que les tâches non closes ; plan et
combats sont rangés en JSON compact dans `engineProbes/{id}`. Le lanceur accepte 240 tâches.

Compléments du 2026-12-12 :
- Bornes d'une configuration : 40 graines par duel, 8 builds, 10 profils, 8 adversaires ; caractéristiques de −1 000 à 3 000
  (une valeur négative vient du malus d'un composant).
- Adversaire seulement (`seul`) : un build ou un profil ainsi marqué ne fait pas de candidat ; il en faut au moins un de
  chaque qui soit candidat. Seuls les candidats comptent dans le nombre de combats.
- Modèles de profil proposés par `engineTournamentOptions` : robots de test `Tests/Test_<Nom>.ts` et livres des poireaux
  `Main/<Nom>_Book.ts` du commit en ligne, gardés seulement si leurs neuf poids sont des niveaux nommés.
- Réglages prêts (`readyConfigs`, menu « Réglages prêts » de l'écran) : le défaut (4 builds de niveau 100 × 5 profils × 4
  adversaires × 6 graines = 480 combats), « PT de Kassbi » (le build réel de Kassbi après son restat, 14 PT, l'ancien à 10 PT, des
  variantes à 13 et 15 PT et un build mage, 15 graines, 180 combats) et « Force contre mage » (le build réel de Kassbi sous six profils, les cinq typés et le sien, contre le
  seul adversaire Magie · Equilibre, 30 graines, 180 combats).
- Chaque tournoi enregistre la version de l'IA jouée (`version`) et ses graines (`graines`). L'écran cumule les tournois cochés
  de mêmes builds, profils et adversaires (`tournoi_cumul.dart`), un jeu de tableaux par version, ou un seul si les versions
  sont groupées. Un combat candidat contre lui-même (même build, même profil) mesure le bruit : compté à part (`miroirs`).
- Écran : deux onglets, « Résultats » et « Réglages et lancement », en cartes.

## Combats archivés (2026-12-12)

Chaque combat joué par le moteur est gardé en entier : déroulé (`fight` : entités, carte, actions) et journaux des IA (`logs`),
tels que les rend le générateur (`Outcome.toJson()`). Le lanceur écrit une archive par tâche, une ligne JSON par combat, gzip,
à une adresse signée bornée à 20 Mo : `moteur/combats/{id}/t{tâche}.json.gz`, hors du préfixe `moteur/sondes/` et donc hors de
sa règle de cycle de vie : rien ne les supprime. `engineProbes/{id}.archives` dit qu'une exécution en a ; `graines` porte les
graines d'un tournoi. Lecture : `archivedFight` (flux, une ligne à la fois), sortie par l'export `?probe=<id>&combat=<clé>`.
Les exécutions d'avant ce changement n'ont pas d'archive : un combat de tournoi se rejoue à l'identique avec sa graine, le
commit et les builds.
