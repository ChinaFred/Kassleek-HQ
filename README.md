# Kass'leek HQ

App Flutter (mobile et web) de pilotage multi-comptes Leek Wars, adossée à Firebase.
Instructions de travail : `CLAUDE.md`. Ce que fait l'app aujourd'hui, et le statut des jalons : `docs/jalons.md`. Décisions : `docs/decisions/`
(ADR-001 infrastructure, 002 mises à jour, 003 déploiement des IA par HQ, 004 lecteur de combat `lecteur/`, 005 moteur de
combat `moteur/` sur Cloud Run). Dépôt d'IA d'un utilisateur : `docs/manuel-depot-ia.md`.

- App : `flutter run -d chrome` (web) ou sur un appareil.
- Functions : `cd functions && npm install && npm run build`.
