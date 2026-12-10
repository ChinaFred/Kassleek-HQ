import 'package:material_ui/material_ui.dart';

import '../../core/server.dart';

/// « Réglages du déploiement » (replié) : « Qui déploie », workflow GitHub ou HQ (ADR-003, un seul chemin actif).
/// Changement par `setDeployMode` après confirmation ; il ne change pas ce qui est affiché comme en ligne.
class ReglagesDeploiement extends StatefulWidget {
  const ReglagesDeploiement({
    super.key,
    required this.hq,
    required this.onChanged,
  });
  final bool hq;
  final Future<void> Function() onChanged;

  @override
  State<ReglagesDeploiement> createState() => _ReglagesDeploiementState();
}

class _ReglagesDeploiementState extends State<ReglagesDeploiement> {
  final _busy = ValueNotifier<bool>(false);

  Future<void> _set(bool hq) async {
    if (hq == widget.hq) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          hq
              ? 'Passer au déploiement par HQ ?'
              : 'Revenir au workflow GitHub ?',
        ),
        content: Text(
          hq
              ? 'HQ écrira lui-même les IA sur tes comptes. Le workflow deploy-leek.yml ne sera plus lancé.'
              : 'HQ lancera le workflow deploy-leek.yml de ton dépôt, qui déploie avec les secrets Leek Wars de GitHub. '
                    'Le redéploiement d\'une version antérieure ne sera plus possible depuis HQ.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(hq ? 'Passer à HQ' : 'Revenir au workflow'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _busy.value = true;
    try {
      await callServer('setDeployMode', {'mode': hq ? 'hq' : 'workflow'});
      await widget.onChanged();
    } on ServerException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Qui déploie : $e')));
      }
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text('Réglages du déploiement', style: theme.textTheme.titleLarge),
      subtitle: Text(
        'Qui déploie : ${widget.hq ? 'HQ' : 'le workflow GitHub'}',
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Qui déploie', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        ValueListenableBuilder(
          valueListenable: _busy,
          builder: (context, busy, _) => SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Workflow GitHub')),
              ButtonSegment(value: true, label: Text('HQ')),
            ],
            selected: {widget.hq},
            onSelectionChanged: busy ? null : (v) => _set(v.first),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          widget.hq
              ? 'HQ écrit lui-même les IA sur tes comptes, avec leurs mots de passe enregistrés ici. '
                    'Le jeton GitHub n\'a besoin que de la lecture. Le workflow deploy-leek.yml n\'est plus lancé.'
              : 'HQ lance le workflow deploy-leek.yml de ton dépôt, qui déploie avec les secrets Leek Wars de GitHub.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
