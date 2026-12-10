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
    throw ServerException(
      '${e.message ?? e.code} [${e.code}]',
      code: e.code,
      texte: e.message ?? e.code,
      details: e.details,
    );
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
