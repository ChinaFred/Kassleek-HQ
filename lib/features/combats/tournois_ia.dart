import 'package:material_ui/material_ui.dart';

import 'tournoi_ia_semaine.dart';
import 'tournois_jeu.dart';

/// Onglet « Tournois » de l'écran Combats : le tournoi d'IA de Leek Wars, semaine par semaine
/// (`tournoi_ia_semaine.dart`), ou les tournois quotidiens du jeu de chaque poireau, éleveur et équipe
/// (`tournois_jeu.dart`).
class TournoisIa extends StatefulWidget {
  const TournoisIa({super.key});

  @override
  State<TournoisIa> createState() => _TournoisIaState();
}

class _TournoisIaState extends State<TournoisIa> {
  /// Vue affichée : 0 le tournoi d'IA, 1 les tournois du jeu.
  int _vue = 0;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Tournoi d\'IA')),
            ButtonSegment(value: 1, label: Text('Tournois du jeu')),
          ],
          selected: {_vue},
          showSelectedIcon: false,
          onSelectionChanged: (v) => setState(() => _vue = v.first),
        ),
      ),
      const SizedBox(height: 12),
      _vue == 1 ? const TournoisJeu() : const TournoiIaSemaine(),
    ],
  );
}
