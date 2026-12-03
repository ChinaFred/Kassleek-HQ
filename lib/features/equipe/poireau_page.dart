import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/items.dart';
import '../combats/fight_tile.dart';
import '../../core/server.dart';

/// Fiche d'un poireau : caractéristiques et équipement, modifiable depuis l'inventaire du compte.
class PoireauPage extends StatefulWidget {
  const PoireauPage({super.key, required this.leekId});
  final int leekId;

  @override
  State<PoireauPage> createState() => _PoireauPageState();
}

class _PoireauPageState extends State<PoireauPage> {
  final _busy = ValueNotifier<bool>(false);

  Future<void> _equip(String kind, String op, int itemId) async {
    _busy.value = true;
    try {
      await callServer('equip', {
        'leekId': widget.leekId,
        'kind': kind,
        'op': op,
        'itemId': itemId,
      });
    } on ServerException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Équipement : $e')));
      }
    } finally {
      _busy.value = false;
    }
  }

  Future<void> _pick(
    String kind,
    Map<String, dynamic> leek,
    Map<String, dynamic>? account,
    Map<String, dynamic> cat,
  ) async {
    final list = kind == 'weapon' ? 'weapons' : 'chips';
    final inv = List<Map<String, dynamic>>.from(
      (account?['inventory']?[list] as List?) ?? const [],
    );
    final error = account?['inventoryError'] as String?;
    final level = leek['level'] as int;
    final chosen = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        if (inv.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              error ?? 'Aucun objet libre de ce type dans l\'inventaire du compte. Lance une synchro si tu viens d\'en acheter.',
            ),
          );
        }
        inv.sort(
          (a, b) =>
              ((cat['${kind}_${b['template']}'] as Map?)?['level'] as int? ?? 0)
                  .compareTo(
                    (cat['${kind}_${a['template']}'] as Map?)?['level']
                            as int? ??
                        0,
                  ),
        );
        return ListView(
          shrinkWrap: true,
          children: [
            for (final it in inv)
              Builder(
                builder: (_) {
                  final info = cat['${kind}_${it['template']}'] as Map?;
                  final name = info?['name'] as String? ?? '#${it['template']}';
                  final need = info?['level'] as int?;
                  final tooHigh = need != null && need > level;
                  return ListTile(
                    leading: ItemImage(kind: kind, name: name, size: 40),
                    title: Text(name),
                    subtitle: Text(
                      'Niveau ${need ?? '?'}${(it['quantity'] as int? ?? 1) > 1 ? ' · ×${it['quantity']}' : ''}'
                      '${tooHigh ? ' · trop élevé pour ce poireau' : ''}',
                    ),
                    enabled: !tooHigh,
                    onTap: () => Navigator.pop(ctx, it['id'] as int),
                  );
                },
              ),
          ],
        );
      },
    );
    if (chosen != null) await _equip(kind, 'add', chosen);
  }

  @override
  Widget build(BuildContext context) {
    final db = FirebaseFirestore.instance;
    return StreamBuilder(
      stream: db.doc('leeks/${widget.leekId}').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return Scaffold(
            appBar: AppBar(),
            body: Center(child: Text('Erreur : ${snap.error}')),
          );
        }
        final l = snap.data?.data();
        if (l == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: CircularProgressIndicator()),
          );
        }
        final stats = Map<String, dynamic>.from(l['stats'] as Map);
        return Scaffold(
          appBar: AppBar(
            title: Text(l['name'] as String),
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(4),
              child: ValueListenableBuilder(
                valueListenable: _busy,
                builder: (_, busy, _) => busy
                    ? const LinearProgressIndicator()
                    : const SizedBox(height: 4),
              ),
            ),
          ),
          body: StreamBuilder(
            stream: db.doc('accounts/${l['farmerId']}').snapshots(),
            builder: (context, accSnap) => StreamBuilder(
              stream: catalogStream,
              builder: (context, catSnap) {
                final cat = catSnap.data ?? {};
                final account = accSnap.data?.data();

                Widget items(String kind) {
                  final list = List<Map<String, dynamic>>.from(
                    (l[kind == 'weapon' ? 'weapons' : 'chips'] as List).map(
                      (e) => Map<String, dynamic>.from(e as Map),
                    ),
                  );
                  final max =
                      l[kind == 'weapon' ? 'maxWeapons' : 'maxChips'] as int?;
                  final full = max != null && list.length >= max;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${kind == 'weapon' ? 'Armes' : 'Puces'} (${list.length}${max == null ? '' : ' / $max'})',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          ValueListenableBuilder(
                            valueListenable: _busy,
                            builder: (_, busy, _) => TextButton.icon(
                              onPressed: busy || full
                                  ? null
                                  : () => _pick(kind, l, account, cat),
                              icon: const Icon(Icons.add),
                              label: Text(full ? 'Complet' : 'Équiper'),
                            ),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final it in list)
                            ValueListenableBuilder(
                              valueListenable: _busy,
                              builder: (_, busy, _) => InputChip(
                                avatar: ItemImage(
                                  kind: kind,
                                  name:
                                      (cat['${kind}_${it['template']}']
                                              as Map?)?['name']
                                          as String? ??
                                      '#${it['template']}',
                                  size: 24,
                                ),
                                label: Text(
                                  (cat['${kind}_${it['template']}']
                                              as Map?)?['name']
                                          as String? ??
                                      '#${it['template']}',
                                ),
                                onDeleted: busy
                                    ? null
                                    : () => _equip(
                                        kind,
                                        'remove',
                                        it['id'] as int,
                                      ),
                                deleteButtonTooltipMessage: 'Retirer',
                                deleteIcon: const Icon(Icons.close, size: 18),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                    ],
                  );
                }

                final invError = account?['inventoryError'] as String?;
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(
                      '${l['farmerName']}${l['teamName'] == null ? '' : ' · équipe ${l['teamName']}'}',
                    ),
                    Text(
                      'Niveau ${l['level']} · talent ${l['talent']} · ${l['victories']} V / ${l['draws']} N / ${l['defeats']} D'
                      '${(l['capital'] as int? ?? 0) > 0 ? ' · ${l['capital']} points de capital libres' : ''}',
                    ),
                    if (invError != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          'Inventaire indisponible : $invError',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    const SizedBox(height: 16),
                    items('weapon'),
                    items('chip'),
                    Text(
                      'Caractéristiques',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final e in statLabels.entries)
                          Chip(
                            label: Text('${e.value} ${stats[e.key] ?? '?'}'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Derniers combats',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    StreamBuilder(
                      stream: mine('fights')
                          .where('usNames', arrayContains: l['name'])
                          .orderBy('date', descending: true)
                          .limit(20)
                          .snapshots(),
                      builder: (context, fSnap) {
                        if (fSnap.hasError) {
                          return Text('Erreur : ${fSnap.error}');
                        }
                        final docs = fSnap.data?.docs ?? [];
                        if (fSnap.hasData && docs.isEmpty) {
                          return const Text('Aucun combat enregistré.');
                        }
                        return Column(
                          children: [for (final d in docs) FightTile(d.data())],
                        );
                      },
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}
