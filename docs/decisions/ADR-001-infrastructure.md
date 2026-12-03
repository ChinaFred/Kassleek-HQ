# ADR-001 — Infrastructure : Firebase

Statut : accepté le 2026-12-03. Plateformes : mobile et web (pas de desktop).

## Décision

- **Firestore** : base de données. **Firebase Auth** (Google) : connexion. **Hosting** : version web.
- **Cloud Functions (Node/TypeScript)** : seul endroit qui parle à Leek Wars, à GitHub et à Claude.
- **Secrets Manager** : mots de passe des comptes Leek Wars, clé Claude, jeton GitHub. Jamais dans l'app ni dans Git.
- **GitHub Actions** de `leekwars-ais` : déploiement, combats, archive. Une fonction déclenche le workflow
  (`workflow_dispatch`) ; l'app ne lance aucun script Python.

## Pourquoi

Une app mobile ou web ne peut pas exécuter les scripts garden (Python). Une API facturée (Claude) ne s'appelle
jamais depuis le client. Un seul projet couvre base, connexion, serveur et hébergement.

## Données (Firestore, premier jet)

`accounts` (compte Leek Wars, sans mot de passe) · `teams` · `leeks` · `fights` · `aiVersions` ·
`recommendations` (état : proposée, validée, injectée) · `costs` (un poste par type d'appel Claude).

## Règles

- Accès : un seul administrateur (claim `admin`). Tout le reste est refusé (`firestore.rules`).
- Tout appel Claude : un poste de coût, un plafond journalier, confirmation avant un lot.
- Aucune IA n'écrit dans le code des IA sans validation de l'utilisateur.

## À faire à la main (l'agent ne demande jamais un secret dans le chat)

1. Créer le projet Firebase, passer en plan Blaze (Functions), poser une alerte de budget.
2. Activer Auth Google ; créer Firestore en région Europe ; attribuer le claim `admin` à ton compte.
3. `firebase functions:secrets:set LEEKWARS_ACCOUNTS`, `ANTHROPIC_API_KEY`, `GITHUB_TOKEN`
   (jeton fine-grained limité à `leekwars-ais`, droits Actions + Issues).
4. Renseigner l'identifiant du projet dans `.firebaserc`.
