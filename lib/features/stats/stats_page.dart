import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/items.dart';
import 'stats.dart';

/// Statistiques : % de victoire et écart au score attendu (pondéré par le talent), selon un critère au choix.
class StatsPage extends StatefulWidget {
  const StatsPage({super.key});

  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage> {
  final _leek = ValueNotifier<String?>(null); // null = tous les poireaux
  final _dim = ValueNotifier<String>('leek');

  static const _dims = {
    'leek': 'Poireau',
    'version': 'Version d\'IA',
    'gap': 'Écart de niveau',
    'level': 'Notre niveau (tranches de 10)',
    'weapon': 'Arme portée',
    'chip': 'Puce portée',
    'type': 'Type de combat',
  };

  static const _types = {
    0: 'solo',
    1: 'fermier',
    2: 'équipe',
    3: 'battle royale',
  };

  Object? Function(Map<String, dynamic>) _key(
    String dim,
    Map<String, dynamic> cat,
  ) {
    Map? us(Map f) => (f['us'] as List?)?.cast<Map>().firstOrNull;
    return switch (dim) {
      'leek' => (f) => us(f)?['name'],
      'version' => (f) {
        final v = f['aiVersion'] as Map?;
        return v == null
            ? 'version inconnue'
            : '${v['commit']} · ${v['version'] ?? v['subject']}';
      },
      'gap' => (f) {
        final a = us(f)?['level'] as num?;
        final b =
            (f['them'] as List?)?.cast<Map>().firstOrNull?['level'] as num?;
        return a == null || b == null ? null : levelGapBucket(b - a);
      },
      'level' => (f) {
        final l = us(f)?['level'] as num?;
        return l == null ? null : '${(l ~/ 10) * 10}–${(l ~/ 10) * 10 + 9}';
      },
      'weapon' =>
        (f) => ((us(f)?['equipment'] as Map?)?['weapons'] as List?)?.map(
          (i) => (cat['weapon_$i'] as Map?)?['name'] ?? '#$i',
        ),
      'chip' => (f) => ((us(f)?['equipment'] as Map?)?['chips'] as List?)?.map(
        (i) => (cat['chip_$i'] as Map?)?['name'] ?? '#$i',
      ),
      'type' => (f) => _types[f['type']] ?? 'type ${f['type']}',
      _ => (f) => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Statistiques')),
      body: StreamBuilder(
        stream: FirebaseFirestore.instance
            .collection('fights')
            .where('status', isEqualTo: 'done')
            .snapshots(),
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(child: Text('Erreur : ${snap.error}'));
          }
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          // Combats de test (contexte 0) exclus.
          final all = snap.data!.docs
              .map((d) => d.data())
              .where((f) => f['context'] != 0)
              .toList();
          if (all.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Aucun combat importé. Lance le workflow « Import des combats » ou des combats depuis l\'app.',
                ),
              ),
            );
          }
          final leeks =
              (all
                    .map(
                      (f) =>
                          ((f['us'] as List?)?.cast<Map>().firstOrNull?['name'])
                              as String?,
                    )
                    .whereType<String>()
                    .toSet()
                    .toList())
                ..sort();
          return StreamBuilder(
            stream: catalogStream,
            builder: (context, catSnap) => ValueListenableBuilder(
              valueListenable: _leek,
              builder: (context, leek, _) => ValueListenableBuilder(
                valueListenable: _dim,
                builder: (context, dim, _) {
                  final fights = leek == null
                      ? all
                      : all
                            .where(
                              (f) =>
                                  (f['us'] as List?)?.cast<Map>().any(
                                    (x) => x['name'] == leek,
                                  ) ??
                                  false,
                            )
                            .toList();
                  final groups =
                      groupBy(
                          fights,
                          _key(dim, catSnap.data ?? {}),
                        ).entries.toList()
                        ..sort((a, b) => b.value.n.compareTo(a.value.n));
                  final total = groupBy(fights, (_) => 'total')['total'];
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Wrap(
                        spacing: 16,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          DropdownButton<String?>(
                            value: leek,
                            items: [
                              const DropdownMenuItem(
                                value: null,
                                child: Text('Tous les poireaux'),
                              ),
                              for (final l in leeks)
                                DropdownMenuItem(value: l, child: Text(l)),
                            ],
                            onChanged: (v) => _leek.value = v,
                          ),
                          DropdownButton<String>(
                            value: dim,
                            items: [
                              for (final e in _dims.entries)
                                DropdownMenuItem(
                                  value: e.key,
                                  child: Text('Par ${e.value.toLowerCase()}'),
                                ),
                            ],
                            onChanged: (v) => _dim.value = v ?? 'leek',
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (total != null)
                        Text(
                          '${total.n} combats · ${_pct(total.winRate)} de victoires · écart au score attendu ${_delta(total.delta)}',
                        ),
                      const SizedBox(height: 4),
                      Text(
                        'Écart > 0 : meilleur que ce que prédit l\'écart de talent. « fragile » : moins de 20 combats.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          columnSpacing: 16,
                          columns: [
                            DataColumn(label: Text(_dims[dim]!)),
                            const DataColumn(
                              label: Text('Combats'),
                              numeric: true,
                            ),
                            const DataColumn(label: Text('V / N / D')),
                            const DataColumn(label: Text('% V'), numeric: true),
                            const DataColumn(
                              label: Text('Attendu'),
                              numeric: true,
                            ),
                            const DataColumn(
                              label: Text('Écart'),
                              numeric: true,
                            ),
                          ],
                          rows: [
                            for (final g in groups)
                              DataRow(
                                cells: [
                                  DataCell(
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 320,
                                      ),
                                      child: Text(
                                        g.key,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                  DataCell(
                                    Text(
                                      '${g.value.n}${g.value.fragile ? ' · fragile' : ''}',
                                    ),
                                  ),
                                  DataCell(
                                    Text(
                                      '${g.value.wins} / ${g.value.draws} / ${g.value.losses}',
                                    ),
                                  ),
                                  DataCell(Text(_pct(g.value.winRate))),
                                  DataCell(
                                    Text(
                                      g.value.expected == null
                                          ? '?'
                                          : _pct(g.value.expected!),
                                    ),
                                  ),
                                  DataCell(
                                    Text(
                                      _delta(g.value.delta),
                                      style: TextStyle(
                                        color: (g.value.delta ?? 0) >= 0
                                            ? Colors.green.shade700
                                            : Theme.of(context)
                                                  .colorScheme
                                                  .error,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  static String _pct(double v) => '${(v * 100).round()} %';
  static String _delta(double? v) => v == null
      ? '?'
      : '${v >= 0 ? '+' : ''}${(v * 100).toStringAsFixed(1)} pts';
}
