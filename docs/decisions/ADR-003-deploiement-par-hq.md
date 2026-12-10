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
- **Écriture par compte** : une tâche par compte, file à une instance, 4 requêtes par seconde au plus. Ordre :
  dossiers absents (les moins profonds d'abord), IA absentes, IA dont le contenu diffère, puis `DEPLOYED.ts` en
  dernier. Chemins acceptés : `src/**/*.ts`, sans `..`, hors `src/_oldLeekScript/`. Seuls les comptes dont
  `ownerUid` est l'appelant sont touchés. Un déploiement en cours au plus par éleveur, 10 par jour.
- **Pendant l'écriture**, HQ bloque ses propres lancements de combat sur ces comptes et signale qu'un combat lancé
  ailleurs peut jouer un code mélangé.
- **Versions** : `deployments/{id}` garde le commit, le numéro, l'état (`ok`, `partiel`, `échec`) et les compteurs de
  chaque compte. Le numéro est un compteur par éleveur, augmenté seulement si `src/` change. `DEPLOYED.ts` garde le
  format `N (sha7) — ligne Version:` que lit `LOG_VERSION` (`archive.ts`). **Un seul numéroteur** : à chaque déploiement,
  HQ fusionne les numéros de `data/publications.json` dans `deployCounters/{uid}` (un commit numéroté par le workflow garde
  son numéro, le suivant vaut le plus grand des deux + 1) ; un nouvel éleveur commence à 1.
- **Source unique de ce qui est en ligne** : la collection `publications`, toutes origines (`origin` : `hq`, `workflow`,
  `ticket`), relue dans `publications.json` à chaque `deployStatus` (id `{compte}-{version}-{date}`, plus d'écrasement quand
  un commit est republié). `deployStatus.comptes` donne, quel que soit le mode, la publication la plus récente de chaque
  compte et l'état du dernier déploiement HQ s'il n'a pas fini `ok`. `checkOnline` compare au `DEPLOYED.ts` du site.
- **Suppression** : HQ liste les IA présentes sur le site et absentes du dépôt ; il ne les met à la corbeille
  qu'après une confirmation qui les liste, sur tous les comptes de l'éleveur.
- **Retour arrière** : redéployer une version publiée (`version` ou `commit`, sur tout ou partie des comptes). Il garde son
  numéro, ajoute une publication datée avec `rollback_of` par compte, et `deployments/{id}` porte `retour`,
  `versionRemplacee` et l'auteur. Jamais de corbeille : les IA plus récentes restent sur le site. Contrôles (décision de
  l'éleveur du 2026-12-10) : un retour vers une version déjà publiée passe si les checks ne sont pas rouges (absents ou en
  cours : accepté ; illisibles : refusé) ; toute autre cible exige des checks verts.
- **Tickets automatiques** (décision de l'éleveur du 2026-12-10) : en mode `hq`, le workflow « Ticket automatique » appelle
  `POST /api/ticket-deploy` (`ticketDeploy`, jeton `TICKET_DEPLOY_TOKEN` distinct de `EXPORT_TOKEN`) au lieu de
  `deploy-leek.yml` ; HQ déploie le commit sur tous les comptes de l'administrateur (`origin: "ticket"`, sans corbeille,
  checks verts exigés). En mode `workflow`, la réponse `{mode: "workflow"}` laisse le workflow lancer `deploy-leek.yml`.
- **Affectation** : choix manuel de l'IA d'un poireau dans sa fiche, indépendant du déploiement (service à vérifier
  dans la documentation de l'API).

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
