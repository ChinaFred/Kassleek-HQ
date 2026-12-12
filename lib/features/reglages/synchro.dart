import 'package:material_ui/material_ui.dart';

import '../../core/server.dart';
import '../combats/releve.dart';

/// Synchro complète avec Leek Wars, lancée par le bouton présent dans la barre de chaque écran ([BoutonSynchro]) :
/// catalogue, poireaux, équipement (armes, puces, composants), inventaire, équipements nommés et combats restants
/// (`syncAccounts`), puis combats joués (`syncFights`). Une seule à la fois pour toute l'app.
class Synchro extends ChangeNotifier {
  bool enCours = false;

  /// Synchros terminées depuis l'ouverture de l'app : un écran qui garde une lecture directe de Leek Wars (combats
  /// restants et compositions de l'écran Combats) la refait quand ce nombre change.
  int passages = 0;

  /// Combats encore en cours sur Leek Wars au dernier relevé.
  int enAttente = 0;

  Future<String>? _courante;

  /// Lance la synchro (ou rend celle en cours) et rend son bilan en clair. Ne lève pas.
  Future<String> lancer() =>
      _courante ??= _lancer().whenComplete(() => _courante = null);

  Future<String> _lancer() async {
    enCours = true;
    notifyListeners();
    final parts = <String>[];
    try {
      try {
        final r = await callServer(
          'syncAccounts',
          null,
          const Duration(minutes: 5),
        ) as Map;
        final failed = ((r['failed'] as List?) ?? const []).join(', ');
        parts.add(
          '${r['ok']} compte(s) à jour'
          '${failed.isEmpty ? '' : ', en échec : $failed'}',
        );
      } on ServerException catch (e) {
        parts.add('comptes non relus ($e)');
      }
      final releve = Releve();
      final b = await releve.lancer();
      releve.dispose();
      enAttente = b.running;
      parts.add(
        b.error == null
            ? texteReleve(b, enCours: false)
            : 'combats non relevés (${b.error})',
      );
    } catch (e, s) {
      debugPrint('Synchro impossible : $e\n$s');
      parts.add('erreur : $e');
    } finally {
      enCours = false;
      passages++;
      notifyListeners();
    }
    return 'Synchro : ${parts.join(' · ')}';
  }
}

/// La synchro de l'app (une seule, partagée par tous les écrans).
final synchro = Synchro();

/// Bouton « Synchroniser avec Leek Wars », dans la barre de chaque écran (posé par `MenuCompte`).
class BoutonSynchro extends StatelessWidget {
  const BoutonSynchro({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: synchro,
    builder: (context, _) => IconButton(
      tooltip: synchro.enCours
          ? 'Synchro avec Leek Wars en cours'
          : 'Synchroniser avec Leek Wars : poireaux, équipement, combats',
      icon: IconeReleve(tourne: synchro.enCours),
      onPressed: synchro.enCours
          ? null
          : () async {
              final messenger = ScaffoldMessenger.maybeOf(context);
              final msg = await synchro.lancer();
              messenger?.showSnackBar(SnackBar(content: Text(msg)));
            },
    ),
  );
}
