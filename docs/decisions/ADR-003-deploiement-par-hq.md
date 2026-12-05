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
  format `N (sha7) — ligne Version:` que lit `LOG_VERSION` (`archive.ts`). Pour l'administrateur, HQ importe une fois
  `data/publications.json` et continue sa numérotation ; un nouvel éleveur commence à 1.
- **Suppression** : HQ liste les IA présentes sur le site et absentes du dépôt ; il ne les met à la corbeille
  qu'après une confirmation qui les liste, sur tous les comptes de l'éleveur.
- **Retour arrière** : redéployer un commit du journal.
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
- Dans le dépôt d'IA, sur accord de l'utilisateur : les tickets automatiques déclenchent HQ au lieu de
  `deploy-leek.yml`, et les outils qui lisent `data/publications.json` et les tags `leek-*` lisent les publications
  de HQ.
- Options écartées : un workflow commun recevant les identifiants (ils apparaîtraient dans les exécutions, et le
  code d'un tiers tournerait sur un runner qui détient les secrets de HQ) ; un assistant de configuration des
  secrets GitHub (le jeton aurait besoin d'écrire Secrets et Workflows).
- À vérifier avant l'étape 2 : durée maximale d'une tâche, débit réel de Leek Wars, taille maximale d'une IA.
