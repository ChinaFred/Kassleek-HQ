# ADR-003 — Déploiement des IA par HQ

- **Statut** : accepté le 2026-12-05 (options et réponses validées par l'utilisateur).
- **Modifie** ADR-001 : « GitHub Actions : déploiement » et « Redéploiement des IA : administrateur seul ».

## Contexte

Le déploiement passe par le workflow `deploy-leek.yml` du dépôt d'IA (`npm run deploy`, `scripts/deploy/`, Node),
avec les identifiants Leek Wars dans les secrets GitHub du dépôt. Un autre éleveur devrait forker, activer les
Actions et recopier ses mots de passe dans GitHub. HQ détient déjà ces mots de passe, chiffrés (`accountSecrets`).

## Décision

- **HQ déploie lui-même.** Une Function lit le commit demandé par l'API GitHub et écrit les IA sur chaque compte
  avec la session Leek Wars existante (`lwAuth`). Le jeton GitHub de l'éleveur suffit en lecture (Contents,
  Metadata, état des checks).
- **Un seul chemin actif par éleveur** : réglage `deployMode` (`workflow` ou `hq`). L'administrateur passe aussi en
  `hq`, après un essai réussi ; `deploy-leek.yml` reste en secours, désactivé tant que le mode `hq` est actif.
- **Commit accepté** : sur la branche par défaut, avec des checks GitHub au vert. Sinon HQ refuse et dit pourquoi.
  Contrôles lus : check-runs et statuts de commit (statut combiné) ; vert s'il y en a au moins un, aucun en échec, aucun
  en cours (un statut rouge ou en attente bloque comme un check-run). Jeton à grain fin : Commit statuses en lecture ; « Checks » n'existe pas pour ce type de jeton, les check-runs ne se lisent donc que sur un dépôt public.
- **Écriture par compte** : une tâche par compte, file à une instance, 4 requêtes par seconde au plus. Ordre :
  dossiers absents (les moins profonds d'abord), IA absentes, IA dont le contenu diffère, puis `DEPLOYED.ts` en
  dernier. Chemins acceptés : `src/**/*.ts`, sans `..`, hors `src/_oldLeekScript/`. Si le dépôt d'IA a `scripts/deploy/compilation.json` (`{ "dossiers": [...] }`), les `.ts` de ces dossiers de `src/` partent compilés en `.js` (`compileSource`, options du `tsconfig.json` du commit, même sortie que `scripts/deploy/sources.mjs`) : le serveur du jeu traduit le TypeScript sous l'horloge du combat, ce qui coupait les IA à hook ; un commit d'avant ce fichier prend la liste de la branche par défaut, pour ne pas laisser de `.js` périmés l'emporter. Seuls les comptes dont
  `ownerUid` est l'appelant sont touchés. Un déploiement en cours au plus par éleveur, 10 par jour.
- **Pendant l'écriture**, HQ bloque ses propres lancements de combat sur ces comptes et signale qu'un combat lancé
  ailleurs peut jouer un code mélangé.
- **Versions** : `deployments/{id}` garde le commit, le numéro, l'état (`ok`, `partiel`, `échec`) et les compteurs de
  chaque compte. Le numéro est un compteur par éleveur, augmenté seulement si `src/` change. `DEPLOYED.ts` garde le
  format `N (sha7) — ligne Version:` que lit `LOG_VERSION` (`archive.ts`). **Un seul numéroteur** : à chaque déploiement,
  HQ fusionne les numéros de `data/publications.json` dans `deployCounters/{uid}` (un commit numéroté par le workflow garde
  son numéro, le suivant vaut le plus grand des deux + 1) ; un nouvel éleveur commence à 1. Un numéro du fichier au-delà du
  dernier numéro connu + 1000 est ignoré.
- **Source unique de ce qui est en ligne** : la collection `publications`, toutes origines (`origin` : `hq`, `workflow`,
  `ticket`), relue dans `publications.json` à chaque `deployStatus`. Le fichier n'est pas fiable (quiconque pousse sur le
  dépôt d'IA l'écrit) : 10 Mo et 4 000 entrées au plus (au-delà, les plus récentes, signalé dans `publicationsErreur`),
  liste fixe de champs typés et bornés (`cleanEntry`) ; `source`, `deploymentId`, `farmerId`, `ownerUid`, `rollback_of` ne
  viennent que du serveur. Id `imp-{uid}-{sha256 de compte|version|date}` (anciens ids reconnus par leur clé, jamais doublés ;
  le document d'un autre éleveur n'est jamais touché). Un import en échec ne bloque pas un déploiement. `deployStatus.comptes` donne, quel que soit le mode, la publication la plus récente de chaque
  compte et l'état du dernier déploiement HQ s'il n'a pas fini `ok`. `checkOnline` compare au `DEPLOYED.ts` du site.
- **Suppression** : HQ liste les IA présentes sur le site et absentes du dépôt ; il ne les met à la corbeille
  qu'après une confirmation qui les liste, sur tous les comptes de l'éleveur.
- **Retour arrière** : redéployer une version publiée (`version` ou `commit`, sur tout ou partie des comptes). Il garde son
  numéro, ajoute une publication datée avec `rollback_of` par compte, et `deployments/{id}` porte `retour`,
  `versionRemplacee` et l'auteur. Jamais de corbeille : les IA plus récentes restent sur le site. Contrôles (décision de
  l'éleveur du 2026-12-10) : un retour vers une version déjà publiée passe si les checks ne sont pas rouges (absents ou en
  cours : accepté ; illisibles : refusé) ; toute autre cible exige des checks verts. Limite acceptée : « déjà publiée » se lit
  dans `publications.json`, que peut forger quiconque pousse sur le dépôt d'IA de l'éleveur ; ce même auteur peut déjà rendre
  la CI verte, un contrôle rouge bloque toujours et seuls les comptes de cet éleveur sont visés.
- **Tickets automatiques** (décision de l'éleveur du 2026-12-10) : en mode `hq`, le workflow « Ticket automatique » pose le
  statut de commit `tickets/tests` (`success`, après `npm run typecheck` et `npm test`) sur le commit poussé (poussé avec
  `GITHUB_TOKEN`, il n'a aucun check-run), puis appelle `POST /api/ticket-deploy` (`ticketDeploy`, jeton
  `TICKET_DEPLOY_TOKEN` distinct de `EXPORT_TOKEN`) au lieu de `deploy-leek.yml`. Le commit doit être la tête actuelle de la
  branche par défaut, aux contrôles verts, sans retour arrière sur aucun compte (sinon 422). Plafonds à part de ceux de
  l'administrateur : 100 tentatives authentifiées par jour (refus compris), 20 déploiements lancés par jour. `ticketDeploy`
  répond vite (la réécriture Hosting coupe à 60 s) : il contrôle, réserve le verrou de l'administrateur et met en file la
  tâche `ticketLaunch`, qui lit le code et lance le déploiement sur tous ses comptes (`origin: "ticket"`, sans corbeille) ;
  un refus à ce stade est journalisé et rend la réservation. En mode `workflow`, la réponse `{mode: "workflow"}` laisse le
  workflow lancer `deploy-leek.yml`.
- **Rotation de `TICKET_DEPLOY_TOKEN`** : ajouter une version au secret (`openssl rand -hex 32 | tr -d '\n' | gcloud secrets
  versions add TICKET_DEPLOY_TOKEN --data-file=-`), redéployer les Functions de HQ (le secret est lu au déploiement), puis
  mettre la même valeur dans le secret GitHub `HQ_TICKET_DEPLOY_TOKEN` du dépôt d'IA et désactiver l'ancienne version. Entre
  les deux, un ticket reçoit 401 : il reste appliqué sur la branche, à déployer depuis HQ.
- **Affectation** : choix manuel de l'IA d'un poireau dans sa fiche (« Agir › IA jouée »), indépendant du déploiement.
  `leekAiChoices` lit l'arbre du compte (`ai/get-farmer-tree`, `leek_ais`) ; `setLeekAi` vérifie que le chemin est dans cet
  arbre, refuse pendant un déploiement du compte, puis appelle `POST leek/set-ai {leek_id, ai_path}` (service relevé dans
  `service/get-all` le 2026-12-11). Plafonds : 200 lectures et 50 changements par jour et par éleveur.

## Étapes

1. Aperçu à blanc : par compte, ce qui serait créé, mis à jour, inchangé, ou présent seulement sur le site.
2. Déploiement en mode `hq` : écriture, `DEPLOYED.ts` numéroté, journal, import de `publications.json`.
3. Retour arrière et suppression sur confirmation.
4. Affectation manuelle d'une IA à un poireau.

## Conséquences

- La logique de `scripts/deploy/` existe en double (dépôt d'IA et `functions/`). Une fixture commune (arbre local,
  arbre distant, actions attendues) les garde alignées tant que `deploy-leek.yml` sert de secours.
- Dans le dépôt d'IA : les tickets automatiques déclenchent HQ en mode `hq` (accordé le 2026-12-10) ; les outils qui
  lisent `data/publications.json` et les tags `leek-*` restent à faire lire les publications de HQ.
- Options écartées : un workflow commun recevant les identifiants (ils apparaîtraient dans les exécutions, et le
  code d'un tiers tournerait sur un runner qui détient les secrets de HQ) ; un assistant de configuration des
  secrets GitHub (le jeton aurait besoin d'écrire Secrets et Workflows).
- À vérifier avant l'étape 2 : durée maximale d'une tâche, débit réel de Leek Wars, taille maximale d'une IA.
