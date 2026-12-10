import 'icones.dart';

import 'package:material_ui/material_ui.dart';

/// Chargement en cours, avec un libellé facultatif.
class EtatChargement extends StatelessWidget {
  const EtatChargement({super.key, this.message});
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            if (message != null) ...[
              const SizedBox(height: 12),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Aucune donnée à montrer, avec une action facultative (bouton).
class EtatVide extends StatelessWidget {
  const EtatVide(this.message, {super.key, this.action, this.icon});
  final String message;
  final Widget? action;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon ?? Icons.inbox_outlined,
              size: 40,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

/// Lecture en échec : message lisible, détail technique en petit, bouton « Réessayer » facultatif.
/// Le détail est journalisé une fois, à l'affichage.
class EtatErreur extends StatefulWidget {
  const EtatErreur(this.message, {super.key, this.detail, this.onRetry});
  final String message;
  final Object? detail;
  final VoidCallback? onRetry;

  @override
  State<EtatErreur> createState() => _EtatErreurState();
}

class _EtatErreurState extends State<EtatErreur> {
  @override
  void initState() {
    super.initState();
    debugPrint('${widget.message} : ${widget.detail ?? '(sans détail)'}');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.warning_amber, size: 40, color: scheme.error),
            const SizedBox(height: 12),
            Text(
              widget.message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            if (widget.detail != null) ...[
              const SizedBox(height: 4),
              SelectableText(
                '${widget.detail}',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            if (widget.onRetry != null) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: widget.onRetry,
                icon: const Icon(HqIcons.reessayer),
                label: const Text('Réessayer'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
