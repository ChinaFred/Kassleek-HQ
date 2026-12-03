import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Appelle une Cloud Function. Rafraîchit le jeton pour que le claim admin soit lu.
/// Lève une [ServerException] avec un message lisible ; l'erreur est journalisée.
Future<dynamic> callServer(
  String name, [
  Map<String, dynamic>? data,
  Duration timeout = const Duration(seconds: 70),
]) async {
  try {
    await FirebaseAuth.instance.currentUser?.getIdToken(true);
    final res = await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable(name, options: HttpsCallableOptions(timeout: timeout))
        .call(data);
    return res.data;
  } on FirebaseFunctionsException catch (e) {
    debugPrint('Function $name échouée : ${e.code} ${e.message}');
    throw ServerException('${e.message ?? e.code} [${e.code}]');
  }
}

class ServerException implements Exception {
  ServerException(this.message);
  final String message;
  @override
  String toString() => message;
}
