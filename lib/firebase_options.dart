import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Configuration Firebase (valeurs publiques, pas de secret).
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) return web;
    // Android et iOS : à générer (google-services.json / GoogleService-Info.plist) avant de les cibler.
    throw UnsupportedError(
      'Firebase n\'est pas encore configuré pour $defaultTargetPlatform.',
    );
  }

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyBiJ50M8zTsNV9DCBsqI1RQORYFIXCT66U',
    authDomain: 'leekwars-ais-prod.firebaseapp.com',
    projectId: 'leekwars-ais-prod',
    storageBucket: 'leekwars-ais-prod.firebasestorage.app',
    messagingSenderId: '405379736046',
    appId: '1:405379736046:web:794080217be061a6f66eff',
  );
}
