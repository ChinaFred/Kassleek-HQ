import '../../core/server.dart';

/// Appelle une Function de relevé du tournoi d'IA tant qu'elle répond `more` (appels courts, repris là où le
/// précédent s'est arrêté). Une coupure passagère (réseau du téléphone, serveur) est rejouée 3 fois. S'arrête au refus de
/// quota de Leek Wars ou à la première erreur rendue ; `progres` reçoit chaque réponse.
Future<void> releverTantQuePlus(
  String nom,
  Map<String, dynamic> donnees,
  void Function(Map rendu) progres, {
  int maxAppels = 40,
}) async {
  for (var tour = 0; tour < maxAppels; tour++) {
    Map? rendu;
    for (var essai = 0; rendu == null; essai++) {
      try {
        rendu =
            await callServer(nom, donnees, const Duration(seconds: 110)) as Map;
      } on ServerException catch (e) {
        final passager = const {
          'unavailable',
          'internal',
          'deadline-exceeded',
          'unknown',
        }.contains(e.code);
        if (!passager || essai >= 3) rethrow;
        await Future<void>.delayed(Duration(seconds: 3 << essai));
      }
    }
    progres(rendu);
    final erreurs = (rendu['erreurs'] as List?) ?? const [];
    if (rendu['quota'] == true || erreurs.isNotEmpty || rendu['more'] != true) {
      return;
    }
  }
}
