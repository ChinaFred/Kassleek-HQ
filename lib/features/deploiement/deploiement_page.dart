import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/etats.dart';
import '../../core/server.dart';
import '../reglages/menu_compte.dart';

/// Redéploiement des IA du dépôt d'IA de l'utilisateur : état (déployé / en attente), lancement, suivi des runs.
class DeploiementPage extends StatefulWidget {
  const DeploiementPage({super.key});

  @override
  State<DeploiementPage> createState() => _DeploiementPageState();
}

class _DeploiementPageState extends State<DeploiementPage> {
  final _status = ValueNotifier<Map?>(null);
  final _error = ValueNotifier<String?>(null);
  final _busy = ValueNotifier<bool>(false);
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final s = await callServer('deployStatus') as Map;
      _status.value = s;
      _error.value = null;
      // Rafraîchit toutes les 15 s tant qu'un déploiement tourne.
      final running = (s['runs'] as List).any(
        (r) => r['status'] != 'completed',
      );
      _timer?.cancel();
      if (running && mounted) {
        _timer = Timer(const Duration(seconds: 15), _load);
      }
    } on ServerException catch (e) {
      _error.value = e.message;
    }
  }

  Future<void> _deploy(Map s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Déployer les IA ?'),
        content: Text(
          'Le code de ${s['repo']}, branche ${s['branch']} (${s['head']['sha']}), sera envoyé sur les comptes Leek Wars de ce dépôt. '
          'Le workflow lance d\'abord les tests ; aucune IA n\'est supprimée.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Déployer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _busy.value = true;
    try {
      await callServer('deployAIs');
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Déploiement lancé.')));
      }
      await Future<void>.delayed(
        const Duration(seconds: 5),
      ); // le temps que GitHub crée le run
      await _load();
    } on ServerException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Déploiement : $e')));
      }
    } finally {
      _busy.value = false;
    }
  }

  static String _date(String? iso) {
    final d = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
    if (d == null) return '?';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)} ${two(d.hour)}:${two(d.minute)}';
  }

  static (IconData, String) _run(Map r) =>
      switch ((r['status'], r['conclusion'])) {
        ('completed', 'success') => (Icons.check_circle, 'Réussi'),
        ('completed', 'failure') => (Icons.error, 'Échec'),
        ('completed', 'cancelled') => (Icons.cancel, 'Annulé'),
        ('completed', _) => (Icons.help, '${r['conclusion']}'),
        _ => (Icons.hourglass_top, 'En cours'),
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Déploiement des IA'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
          const MenuCompte(),
        ],
      ),
      body: ValueListenableBuilder(
        valueListenable: _error,
        builder: (context, error, _) => ValueListenableBuilder(
          valueListenable: _status,
          builder: (context, s, _) {
            if (error != null && s == null) {
              return EtatErreur(
                'État du déploiement indisponible.',
                detail: error,
                onRetry: _load,
              );
            }
            if (s == null) {
              return const EtatChargement(message: 'Lecture du dépôt d\'IA…');
            }
            final pending = s['pending'] as List;
            final runs = s['runs'] as List;
            final running = runs.any((r) => r['status'] != 'completed');
            final deployed = s['deployed'] as Map?;
            final upToDate = s['srcChanged'] != true;
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (error != null)
                  Text(
                    'Dernière actualisation en échec : $error',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                SelectableText(
                  'Déployé : ${deployed == null ? 'aucun tag' : '${_version(deployed['number'], deployed['sha']?.toString().substring(0, 7) ?? '?')} · ${deployed['tag']}'}',
                ),
                if (deployed?['release'] case final String r when r.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 16, bottom: 4),
                    child: Text(
                      r,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(fontStyle: FontStyle.italic),
                    ),
                  ),
                Text(
                  '${s['repo']} · branche ${s['branch']} : ${_version(s['head']['number'], s['head']['sha'])} — ${s['head']['version'] ?? s['head']['subject']}',
                ),
                const SizedBox(height: 8),
                Text(
                  upToDate ? 'Le code des IA sur leek est à jour.' : 'Le code des IA a changé depuis le dernier déploiement.',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 16),
                ValueListenableBuilder(
                  valueListenable: _busy,
                  builder: (_, busy, _) => FilledButton.icon(
                    onPressed: busy || running ? null : () => _deploy(s),
                    icon: const Icon(Icons.rocket_launch),
                    label: Text(
                      running
                          ? 'Déploiement en cours…'
                          : 'Déployer sur tous les comptes',
                    ),
                  ),
                ),
                if (pending.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  Text(
                    'En attente (${pending.length})',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  for (final c in pending)
                    ListTile(
                      dense: true,
                      title: Text('${c['version'] ?? c['subject']}'),
                      subtitle: Text(
                        '${c['sha']} · ${_date(c['date'] as String?)}',
                      ),
                    ),
                ],
                const SizedBox(height: 24),
                Text(
                  'Derniers déploiements',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                for (final r in runs)
                  Builder(
                    builder: (_) {
                      final (icon, label) = _run(r as Map);
                      return ListTile(
                        dense: true,
                        leading: Icon(icon),
                        title: Text(
                          '$label · ${_version(r['number'], r['sha'])}',
                        ),
                        subtitle: Text(
                          [
                            '${_date(r['createdAt'] as String?)} · ${r['event'] == 'workflow_dispatch' ? 'lancé à la main' : r['event']}',
                            if (r['release'] case final String t
                                when t.isNotEmpty)
                              t,
                          ].join('\n'),
                        ),
                        isThreeLine:
                            r['release'] is String &&
                            (r['release'] as String).isNotEmpty,
                        trailing: SelectableText(
                          '${r['id']}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      );
                    },
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// « version N (commit) » quand la publication est numérotée, sinon le commit court.
String _version(Object? number, Object? sha) =>
    number is num ? 'version $number ($sha)' : '$sha';
