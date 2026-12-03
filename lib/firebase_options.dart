import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Configuration Firebase (valeurs publiques, pas de secret).
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) return web;
    if (defaultTargetPlatform == TargetPlatform.android &&
        _androidAppId.isNotEmpty) {
      return android;
    }
    throw UnsupportedError(
      'Firebase n\'est pas encore configuré pour $defaultTargetPlatform.',
    );
  }

  // Android : valeurs publiques lues par le workflow « Déploiement Firebase » auprès de Firebase
  // (apps:sdkconfig) et passées par --dart-define. Vides dans un build local.
  static const _androidApiKey = String.fromEnvironment(
    'FIREBASE_ANDROID_API_KEY',
  );
  static const _androidAppId = String.fromEnvironment(
    'FIREBASE_ANDROID_APP_ID',
  );

  /// Client OAuth web du projet : `google_sign_in` l'exige sur Android.
  static const googleServerClientId = String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
  );

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: _androidApiKey,
    appId: _androidAppId,
    projectId: 'leekwars-ais-prod',
    storageBucket: 'leekwars-ais-prod.firebasestorage.app',
    messagingSenderId: '405379736046',
  );

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyBiJ50M8zTsNV9DCBsqI1RQORYFIXCT66U',
    authDomain: 'leekwars-ais-prod.firebaseapp.com',
    projectId: 'leekwars-ais-prod',
    storageBucket: 'leekwars-ais-prod.firebasestorage.app',
    messagingSenderId: '405379736046',
    appId: '1:405379736046:web:794080217be061a6f66eff',
  );
}
