import 'package:material_ui/material_ui.dart';

import 'items.dart';
import 'theme.dart';

/// Petite étiquette carrée : texte dans `color`, fond teinté, bordure fine.
class Pastille extends StatelessWidget {
  const Pastille(this.text, {super.key, this.color, this.leading});
  final String text;
  final Color? color;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        border: Border.all(color: c.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 4)],
          // Flexible : sur une colonne étroite, le texte est coupé dans le cadre au lieu d'en déborder.
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Talent avec son icône officielle.
class TalentPastille extends StatelessWidget {
  const TalentPastille(this.talent, {super.key});
  final Object? talent;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: 'Talent',
    child: Pastille(
      '${talent ?? '?'}',
      leading: const TalentIcon(size: 14),
      color: Theme.of(context).colorScheme.onSurface,
    ),
  );
}

/// Points de capital à répartir : en or s'il en reste, en gris sinon, rien s'il est inconnu.
class CapitalPastille extends StatelessWidget {
  const CapitalPastille(this.capital, {super.key});
  final Object? capital;

  @override
  Widget build(BuildContext context) {
    // Capital inconnu (synchro sans session) : rien plutôt qu'un 0 faux.
    if (capital is! num) return const SizedBox.shrink();
    final n = (capital as num).toInt();
    final color = n > 0
        ? LwColors.of(context).gold
        : Theme.of(context).colorScheme.onSurfaceVariant;
    if (n <= 0) return Pastille('0 capital', color: color);
    // Colonne étroite (petit écran) : libellé court, le détail reste dans l'info-bulle.
    return LayoutBuilder(
      builder: (context, box) => Tooltip(
        message: '$n point${n == 1 ? '' : 's'} de capital à répartir',
        child: Pastille(
          box.maxWidth < 170 ? '$n capital' : '$n capital à répartir',
          color: color,
        ),
      ),
    );
  }
}
