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
          // Flexible : dans une colonne étroite, le texte passe à la ligne au lieu de déborder.
          Flexible(
            child: Text(
              text,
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
    return Pastille(
      n > 0 ? '$n capital à répartir' : '0 capital',
      color: n > 0
          ? LwColors.of(context).gold
          : Theme.of(context).colorScheme.onSurfaceVariant,
    );
  }
}

/// Bilan en trois pastilles « 12 V », « 1 N », « 7 D » (vert, neutre, rouge ; lettres toujours écrites), suivies d'une
/// légende facultative (« 20 derniers combats »). Un nombre inconnu s'écrit « ? ». Les lecteurs d'écran entendent une
/// phrase complète (« 12 victoires, 1 nul, 7 défaites »).
class PastillesVND extends StatelessWidget {
  const PastillesVND({
    super.key,
    required this.wins,
    required this.draws,
    required this.losses,
    this.legende,
  });
  final int? wins, draws, losses;
  final String? legende;

  @override
  Widget build(BuildContext context) {
    final lw = LwColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    String n(int? v) => v == null ? '?' : '$v';
    String mot(int? v, String un, String plusieurs) =>
        '${n(v)} ${v != null && v > 1 ? plusieurs : un}';
    final phrase = [
      mot(wins, 'victoire', 'victoires'),
      mot(draws, 'nul', 'nuls'),
      mot(losses, 'défaite', 'défaites'),
    ].join(', ');
    return Semantics(
      label: legende == null ? phrase : '$legende : $phrase',
      excludeSemantics: true,
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Pastille('${n(wins)} V', color: lw.winText),
          Pastille('${n(draws)} N', color: lw.draw),
          Pastille('${n(losses)} D', color: lw.lossText),
          if (legende != null)
            Text(
              legende!,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}
