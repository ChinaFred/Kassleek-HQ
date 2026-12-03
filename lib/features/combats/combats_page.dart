import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/server.dart';

/// Lancer des combats solo et voir leurs résultats (sans rejeu).
class CombatsPage extends StatefulWidget {
  const CombatsPage({super.key});

  @override
  State<CombatsPage> createState() => _CombatsPageState();
}

class _CombatsPageState extends State<CombatsPage> {
  final _busy = ValueNotifier<bool>(false);
  final _remaining = ValueNotifier<Map<int, String>>(
    {},
  ); // farmerId -> « 28 / 50 » ou erreur
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _snack(String m) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    }
  }

  /// Met à jour les combats en attente ; recommence toutes les 5 s tant qu'il en reste.
  Future<void> _refresh() async {
    _timer?.cancel();
    try {
      final r = await callServer('refreshFights') as Map;
      if ((r['pending'] as int? ?? 0) > 0 && mounted) {
        _timer = Timer(const Duration(seconds: 5), _refresh);
      }
    } on ServerException catch (e) {
      _snack('Actualisation des combats : $e');
    }
  }

  Future<void> _loadRemaining(int farmerId) async {
    try {
      final g = await callServer('gardenStatus', {'farmerId': farmerId}) as Map;
      _remaining.value = {
        ..._remaining.value,
        farmerId: '${g['fights']} / ${g['maxFights']} combats',
      };
    } on ServerException catch (e) {
      _remaining.value = {
        ..._remaining.value,
        farmerId: 'combats restants inconnus : $e',
      };
    }
  }

  Future<void> _launch(Map<String, dynamic> leek) async {
    final choice = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => _OpponentSheet(leekId: leek['id'] as int),
    );
    if (choice == null) return;
    _busy.value = true;
    try {
      final r = await callServer('startFights', {
        'leekId': leek['id'],
        ...choice,
      }) as Map;
      final n = (r['started'] as List).length;
      _snack(
        '$n combat(s) lancé(s) pour ${leek['name']}${r['stoppedBy'] == null ? '' : ' — arrêt : ${r['stoppedBy']}'}',
      );
      await _loadRemaining(leek['farmerId'] as int);
      await Future<void>.delayed(const Duration(seconds: 3));
      await _refresh();
    } on ServerException catch (e) {
      _snack('Lancement : $e');
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = FirebaseFirestore.instance;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Combats'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(4),
          child: ValueListenableBuilder(
            valueListenable: _busy,
            builder: (_, b, _) =>
                b ? const LinearProgressIndicator() : const SizedBox(height: 4),
          ),
        ),
      ),
      body: StreamBuilder(
        stream: db.collection('leeks').snapshots(),
        builder: (context, leekSnap) {
          if (leekSnap.hasError) {
            return Center(child: Text('Erreur : ${leekSnap.error}'));
          }
          final leeks =
              (leekSnap.data?.docs ?? []).map((d) => d.data()).toList()..sort(
                (a, b) => '${a['farmerName']}${a['name']}'.compareTo(
                  '${b['farmerName']}${b['name']}',
                ),
              );
          final farmers = {
            for (final l in leeks)
              l['farmerId'] as int: l['farmerName'] as String,
          };
          // Charge les combats restants des comptes pas encore vus, après la construction (pas de notification pendant build).
          final missing = farmers.keys
              .where((f) => !_remaining.value.containsKey(f))
              .toList();
          if (missing.isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              for (final f in missing) {
                if (_remaining.value.containsKey(f)) continue;
                _remaining.value = {..._remaining.value, f: '…'};
                _loadRemaining(f);
              }
            });
          }
          return ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              for (final f in farmers.entries) ...[
                ValueListenableBuilder(
                  valueListenable: _remaining,
                  builder: (_, rem, _) => ListTile(
                    title: Text(
                      f.value,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    subtitle: Text(rem[f.key] ?? ''),
                  ),
                ),
                for (final l in leeks.where((l) => l['farmerId'] == f.key))
                  ValueListenableBuilder(
                    valueListenable: _busy,
                    builder: (_, busy, _) => ListTile(
                      dense: true,
                      title: Text(
                        '${l['name']} · niveau ${l['level']} · talent ${l['talent']}',
                      ),
                      trailing: FilledButton.tonal(
                        onPressed: busy ? null : () => _launch(l),
                        child: const Text('Combattre'),
                      ),
                    ),
                  ),
              ],
              const Divider(height: 32),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  'Derniers combats lancés depuis l\'app',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              StreamBuilder(
                stream: db
                    .collection('fights')
                    .where('source', isEqualTo: 'app')
                    .orderBy('launchedAt', descending: true)
                    .limit(50)
                    .snapshots(),
                builder: (context, snap) {
                  if (snap.hasError) {
                    return Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text('Erreur : ${snap.error}'),
                    );
                  }
                  final fights = snap.data?.docs ?? [];
                  if (fights.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        'Aucun combat lancé depuis l\'app pour l\'instant.',
                      ),
                    );
                  }
                  return Column(
                    children: [for (final f in fights) _FightTile(f.data())],
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FightTile extends StatelessWidget {
  const _FightTile(this.f);
  final Map<String, dynamic> f;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (f['status'] != 'done') {
      return ListTile(
        dense: true,
        leading: const Icon(Icons.hourglass_top),
        title: Text('${f['leekName']} · en cours…'),
        subtitle: Text('Combat ${f['id']}'),
      );
    }
    final (icon, color, label) = switch (f['result']) {
      'win' => (Icons.emoji_events, Colors.green, 'Victoire'),
      'loss' => (Icons.close, scheme.error, 'Défaite'),
      _ => (Icons.drag_handle, scheme.outline, 'Nul'),
    };
    String side(List? l) => (l ?? [])
        .map(
          (x) =>
              '${x['name']} (niv ${x['level']}, talent ${x['talent'] ?? '?'})',
        )
        .join(', ');
    return ListTile(
      dense: true,
      leading: Icon(icon, color: color),
      title: Text('$label · ${side(f['us'] as List?)}'),
      subtitle: Text(
        'contre ${side(f['them'] as List?)} · ${f['duration'] ?? '?'} tours · combat ${f['id']}',
      ),
    );
  }
}

/// Choix de l'adversaire : un adversaire proposé, ou N combats contre des adversaires tirés au hasard.
class _OpponentSheet extends StatefulWidget {
  const _OpponentSheet({required this.leekId});
  final int leekId;

  @override
  State<_OpponentSheet> createState() => _OpponentSheetState();
}

class _OpponentSheetState extends State<_OpponentSheet> {
  late final Future<dynamic> _opponents = callServer('fightOpponents', {
    'leekId': widget.leekId,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _opponents,
      builder: (context, snap) {
        if (snap.hasError) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Adversaires : ${snap.error}'),
          );
        }
        if (!snap.hasData) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        final list = snap.data as List;
        return ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final n in [1, 5, 10])
                    ActionChip(
                      label: Text('$n au hasard'),
                      onPressed: () => Navigator.pop(context, {'count': n}),
                    ),
                ],
              ),
            ),
            for (final o in list)
              ListTile(
                title: Text('${o['name']}'),
                subtitle: Text('Niveau ${o['level']} · talent ${o['talent']}'),
                onTap: () => Navigator.pop(context, {'targetId': o['id']}),
              ),
          ],
        );
      },
    );
  }
}
