/// Identité de la version en cours, posée par le workflow « Déploiement Firebase » (--dart-define).
/// En local, les deux valent 0 / '' : aucune vérification de mise à jour.
library;

export 'update_stub.dart'
    if (dart.library.js_interop) 'update_web.dart'
    if (dart.library.io) 'update_io.dart';

/// Numéro de build : nombre de commits de main, identique au versionCode de l'APK.
const appBuild = int.fromEnvironment('APP_BUILD');

/// Version lisible (`version` de pubspec.yaml).
const appVersion = String.fromEnvironment('APP_VERSION');

/// Texte affiché à l'utilisateur ; vide dans un build local.
String get versionLabel => appBuild == 0
    ? 'Version de développement'
    : 'Version $appVersion · build $appBuild';

/// Commit déployé : le web compare celui de `release.json` en ligne.
const appCommit = String.fromEnvironment('APP_COMMIT');

/// Site qui sert l'app web, l'APK et leurs manifestes.
const hostingUrl = 'https://leekwars-ais-prod.web.app';

/// Notes des 5 dernières nouveautés et corrections (JSON `[{build, date, text}]`), posées au build par
/// `tool/release_notes.sh` ; vide dans un build local.
const appReleaseNotes = String.fromEnvironment('APP_RELEASE_NOTES');
