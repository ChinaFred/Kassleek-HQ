/// Identité de la version en cours, posée par le workflow « Déploiement Firebase » (--dart-define).
/// En local, les deux valent 0 / '' : aucune vérification de mise à jour.
library;

export 'update_stub.dart'
    if (dart.library.js_interop) 'update_web.dart'
    if (dart.library.io) 'update_io.dart';

/// Numéro de build : nombre de commits de main, identique au versionCode de l'APK.
const appBuild = int.fromEnvironment('APP_BUILD');

/// Commit déployé : le web compare celui de `release.json` en ligne.
const appCommit = String.fromEnvironment('APP_COMMIT');

/// Site qui sert l'app web, l'APK et leurs manifestes.
const hostingUrl = 'https://leekwars-ais-prod.web.app';
