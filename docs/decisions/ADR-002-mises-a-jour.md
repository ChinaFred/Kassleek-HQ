# ADR-002 — Distribution et mise à jour de l'app (web, Android)

- **Statut** : accepté le 2026-12-03 (proposition validée par l'utilisateur)
- **Modèle** : Kass'Beer, ADR-012 (APK et manifeste sur Firebase Hosting)

## Décision

- **Web** : chaque déploiement publie `release.json` (`commit`). L'app le relit au lancement puis toutes les
  10 minutes ; un autre commit affiche un bandeau « Recharger ». HTML, JS et JSON sont servis en `no-cache`.
- **Android** : APK signé et manifeste `apk_release.json` (`version`, `build_number`, `size_bytes`, `sha256`,
  `commit`, `built_at`, `notes`) sur Hosting. Au lancement, l'app compare `build_number` à son build ; la fenêtre
  propose « Mettre à jour », télécharge dans `cacheDir/updates/`, et le canal Kotlin `kassleek/updates` vérifie
  SHA-256, paquet et `versionCode` avant d'ouvrir l'installateur d'Android. Première installation : menu ⋮ du
  web › « Télécharger l'app Android ». Pas d'App Distribution (deux utilisateurs).
- **Build** : nombre de commits de `main` (`git rev-list --count`), sans incrément manuel. Nom : `version` de
  `pubspec.yaml`. Nouvel APK seulement si `lib/`, `android/` ou `pubspec.*` ont changé depuis le commit de l'APK
  en ligne ; sinon le workflow remet en ligne la paire actuelle après contrôle de taille et de SHA-256.
- **Signature** : clé PKCS12 créée une fois par le workflow dans Secret Manager (`ANDROID_KEYSTORE`,
  `ANDROID_KEYSTORE_PASSWORD`). La perdre oblige à désinstaller puis réinstaller l'app.
- **Firebase Android** : le workflow enregistre l'app `com.kassleek.kassleek_hq` et les empreintes de la clé,
  puis passe la clé API, l'appId et le client OAuth web (valeurs publiques) par `--dart-define`. Connexion
  Google par `google_sign_in` sur Android, fenêtre surgissante sur le web.
- **iOS** : exclu (compte Apple Developer facturé 99 $ par an). Sur iPhone, la version web s'ajoute à l'écran
  d'accueil.
