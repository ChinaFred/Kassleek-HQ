import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Appelle une Cloud Function. Rafraîchit le jeton pour que le claim admin soit lu ; si ce rafraîchissement échoue
/// faute de réseau, l'appel part quand même avec le jeton en cache (valable une heure).
/// Lève une [ServerException] avec un message lisible ; l'erreur est journalisée.
Future<dynamic> callServer(
  String name, [
  Map<String, dynamic>? data,
  Duration timeout = const Duration(seconds: 70),
]) async {
  try {
    await _rafraichirJeton();
    final res = await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable(name, options: HttpsCallableOptions(timeout: timeout))
        .call(data);
    return res.data;
  } on FirebaseAuthException catch (e) {
    // Jeton refusé (session révoquée, compte désactivé) : seul cas où le rafraîchissement arrête l'appel.
    debugPrint('Function $name : jeton refusé : ${e.code} ${e.message}');
    throw ServerException(
      'Session expirée : déconnecte-toi puis reconnecte-toi. [${e.code}]',
      code: e.code,
      texte: 'Session expirée : déconnecte-toi puis reconnecte-toi.',
    );
  } on FirebaseFunctionsException catch (e) {
    debugPrint('Function $name échouée : ${e.code} ${e.message}');
    if (_sansReseau(e.code, e.message)) {
      throw ServerException(_messageSansReseau, code: e.code);
    }
    throw ServerException(
      '${e.message ?? e.code} [${e.code}]',
      code: e.code,
      texte: e.message ?? e.code,
      details: e.details,
    );
  }
}

const _messageSansReseau =
    'Connexion au serveur perdue : vérifie le réseau puis réessaie.';

/// Coupure réseau côté appareil : le plugin rend `unavailable` ou `internal` avec un message technique en anglais,
/// alors que les refus du serveur portent un message en français, laissé tel quel.
bool _sansReseau(String code, String? message) {
  final m = (message ?? '').toLowerCase();
  if (code == 'unavailable' && (m.isEmpty || m == code)) return true;
  return (code == 'unavailable' || code == 'internal' || code == 'unknown') &&
      (m.contains('network') ||
          m.contains('unable to resolve host') ||
          m.contains('failed to connect') ||
          m.contains('socket') ||
          m.contains('connection'));
}

/// Rafraîchit le jeton, un second essai après une seconde si le réseau manque. Une erreur réseau est ignorée : le
/// jeton en cache sert, et l'appel qui suit dira si le serveur est joignable. Tout autre refus remonte.
Future<void> _rafraichirJeton() async {
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) return;
  for (var essai = 0; ; essai++) {
    try {
      await user.getIdToken(true);
      return;
    } on FirebaseAuthException catch (e) {
      if (e.code != 'network-request-failed') rethrow;
      debugPrint('Rafraîchissement du jeton sans réseau (essai ${essai + 1})');
      if (essai >= 1) return;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }
}

class ServerException implements Exception {
  ServerException(this.message, {this.code, String? texte, this.details})
    : texte = texte ?? message;
  final String message;

  /// Code de l'erreur (`failed-precondition`…), message du serveur sans ce code, et `details` joints par le serveur.
  final String? code;
  final String texte;
  final Object? details;

  /// `details.reason` d'un refus prévu par le serveur (ex. `choose-replacement`), sinon null.
  String? get reason => switch (details) {
    {'reason': final String r} => r,
    _ => null,
  };
  @override
  String toString() => message;
}
