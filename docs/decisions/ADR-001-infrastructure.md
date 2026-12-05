# ADR-001 — Infrastructure : Firebase

Statut : accepté le 2026-12-03. Plateformes : mobile et web (pas de desktop).

## Décision

- **Firestore** : base de données. **Firebase Auth** (Google) : connexion. **Hosting** : version web.
- **Cloud Functions (Node/TypeScript)** : seul endroit qui parle à Leek Wars, à GitHub et à Claude.
- **Secrets Manager** : mots de passe des comptes Leek Wars, clé Claude, jeton GitHub. Jamais dans l'app ni dans Git.
- **GitHub Actions** de `leekwars-ais` : déploiement, combats, archive. Une fonction déclenche le workflow
  (`workflow_dispatch`) ; l'app ne lance aucun script Python. Déploiement par HQ lui-même : ADR-003.

## Pourquoi

Une app mobile ou web ne peut pas exécuter les scripts garden (Python). Une API facturée (Claude) ne s'appelle
jamais depuis le client. Un seul projet couvre base, connexion, serveur et hébergement.

## Données (Firestore, premier jet)

Espaces par utilisateur (`ownerUid`) depuis le 2026-12-03 ; voir « Règles ».

`accounts` (compte Leek Wars, sans mot de passe) · `teams` · `leeks` · `fights` · `aiVersions` ·
`recommendations` (état : proposée, validée, injectée) · `costs` (un poste par type d'appel Claude).

## Comptes Leek Wars

Ajoutés dans l'app par identifiant et mot de passe. La Function `addAccount` vérifie auprès de Leek Wars, chiffre
le mot de passe (AES-256-GCM, clé `ACCOUNTS_KEY` dans Secret Manager, créée par le workflow) et le range dans
`accountSecrets`, fermé à tout client par `firestore.rules`. Jamais journalisé, jamais renvoyé.

## Règles

- Accès : l'administrateur (claim `admin`) et les membres qu'il invite par adresse Google (`members/{email}`).
  Chaque membre a son espace : `accounts`, `leeks`, `fights` et `analyses` portent `ownerUid`, et un membre ne lit
  que les siens. Un compte Leek Wars n'a qu'un propriétaire. Aucun client n'écrit : tout passe par les Functions.
- Gestion des membres : administrateur seul. Redéploiement des IA : chaque éleveur, sur ses comptes (ADR-003). Clé Claude : une par utilisateur.
- Tout appel Claude : un poste de coût, un plafond journalier, confirmation avant un lot.
- Aucune IA n'écrit dans le code des IA sans validation de l'utilisateur.

## Déploiement

Workflow `.github/workflows/firebase-deploy.yml` : à chaque push sur `main` (ou à la main), construit l'app web,
déploie Functions, règles Firestore et Hosting, puis pose le claim `admin` sur `ADMIN_EMAIL` (idempotent).

## À faire à la main (l'agent ne demande jamais un secret dans le chat)

1. Plan Blaze sur le projet `leekwars-ais-prod`, avec une alerte de budget.
2. Activer Auth Google (Authentication > Sign-in method) et créer l'app Web (fait).
3. Compte de service pour le déploiement : Google Cloud > IAM > Comptes de service > créer, rôles
   « Administrateur Firebase », « Administrateur Cloud Functions », « Utilisateur du compte de service »,
   « Administrateur Firebase Authentication », « Administrateur Secret Manager ». Créer une clé JSON et la poser dans GitHub (Kassleek-HQ >
   Settings > Secrets and variables > Actions) sous `FIREBASE_SERVICE_ACCOUNT`.
4. Variable GitHub (même page, onglet Variables) `ADMIN_EMAIL` = ton adresse Google.
5. J3 : secret GitHub `LEEKWARS_GITHUB_TOKEN` dans Kassleek-HQ (jeton fine-grained limité à `Leekwars-AIs` : Actions
   lecture/écriture, Contents lecture, Issues lecture/écriture). Le workflow le recopie dans Secret Manager.
6. J6 : aucune clé Claude partagée. Chaque utilisateur saisit la sienne dans l'app ; elle est chiffrée avec
   `ACCOUNTS_KEY` dans `userSecrets/{uid}`, que les règles ferment à tout client.

## Dépôt d'IA par utilisateur (2026-12-03)

- Chaque utilisateur choisit son dépôt d'IA et saisit un jeton GitHub à grain fin limité à ce dépôt (Actions
  lecture/écriture, Contents lecture, Issues lecture/écriture). Le jeton est vérifié, chiffré dans
  `userGithub/{uid}` (AAD `github:{uid}`, collection fermée aux clients) et jamais renvoyé. Seconde exception à
  « aucun secret dans l'app », validée par l'utilisateur le 2026-12-03.
- Sans choix, l'administrateur garde `ChinaFred/Leekwars-AIs` et `LEEKWARS_GITHUB_TOKEN`.
- Déploiement des IA, code lu par les recommandations et tickets passent par le dépôt de l'appelant ; une
  recommandation garde le dépôt dont le code a servi et n'ouvre de ticket que là. Manuel : `docs/manuel-depot-ia.md`.
