import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Bulle d'un fil avec Claude : bot à gauche (fond des lignes zébrées), éleveur à droite (couleur primaire atténuée).
/// Partagée par les fils de recommandations (fiche du poireau) et les questions de l'écran Statistiques.
class Bulle extends StatelessWidget {
  const Bulle({super.key, required this.bot, required this.child});
  final bool bot;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    return Align(
      alignment: bot ? Alignment.centerLeft : Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Container(
          margin: EdgeInsets.only(
            top: 8,
            left: bot ? 0 : 32,
            right: bot ? 32 : 0,
          ),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: bot ? lw.row : scheme.primaryContainer,
            border: Border.all(color: bot ? scheme.outline : scheme.primary),
          ),
          child: child,
        ),
      ),
    );
  }
}
