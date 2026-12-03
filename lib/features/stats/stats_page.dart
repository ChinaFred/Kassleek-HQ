import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../optimisation/recommandations.dart';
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

  /// Incrémenté par « Réessayer » : recrée le flux Firestore après une erreur.
  int _essai = 0;

  static const _dims = {
    'leek': 'Poireau',
    'version': 'Version d\'IA',
    'gap': 'Écart de niveau',
    'level': 'Notre niveau (tranches de 10)',
    'weapon': 'Arme portée',
    'chip': 'Puce portée',
    'type': 'Type de combat',
    'week': 'Semaine',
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
      // Combat d'équipe ou fermier : compté pour chacun de nos poireaux.
      'leek' => (f) => (f['us'] as List?)?.map((x) => (x as Map)['name']),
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
      'week' => (f) => _week(f['date']),
      _ => (f) => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Statistiques')),
      body: StreamBuilder(
        key: ValueKey(_essai),
        stream: mine('fights').where('status', isEqualTo: 'done').snapshots(),
        builder: (context, snap) {
          if (snap.hasError) {
            return EtatErreur(
              'Lecture des combats impossible.',
              detail: snap.error,
              onRetry: () => setState(() => _essai++),
            );
          }
          if (!snap.hasData) {
            return const EtatChargement(message: 'Chargement des combats…');
          }
          // Combats de test (contexte 0) exclus.
          final all = snap.data!.docs
              .map((d) => d.data())
              .where((f) => f['context'] != 0)
              .toList();
          if (all.isEmpty) {
            return const EtatVide(
              'Aucun combat importé. Lance le workflow « Import des combats » ou des combats depuis l\'app.',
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
                      ).entries.toList()..sort(
                        (a, b) => dim == 'week'
                            ? b.key.compareTo(a.key) // la plus récente d'abord
                            : b.value.n.compareTo(a.value.n),
                      );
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
                      _Decryptage(
                        scope: leek ?? 'Tous les poireaux',
                        tables: () => {
                          for (final d in _dims.keys)
                            _dims[d]!: _rows(
                              groupBy(fights, _key(d, catSnap.data ?? {})),
                            ),
                        },
                      ),
                      if (leek != null)
                        Recommandations(
                          key: ValueKey(leek),
                          leekName: leek,
                          tables: () => {
                            for (final d in _dims.keys)
                              _dims[d]!: _rows(
                                groupBy(fights, _key(d, catSnap.data ?? {})),
                              ),
                          },
                        )
                      else
                        const Text(
                          'Choisis un poireau pour obtenir des recommandations.',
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
                                            ? LwColors.of(context).winText
                                            : LwColors.of(context).lossText,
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

  /// Lignes envoyées à Claude : les 25 groupes les plus fournis d'un critère.
  static List<Map<String, Object?>> _rows(Map<String, Agg> groups) {
    final list = groups.entries.toList()
      ..sort((a, b) => b.value.n.compareTo(a.value.n));
    return [
      for (final g in list.take(25))
        {
          'groupe': g.key,
          'combats': g.value.n,
          'V/N/D': '${g.value.wins}/${g.value.draws}/${g.value.losses}',
          '%V': _pct(g.value.winRate),
          'attendu': g.value.expected == null ? null : _pct(g.value.expected!),
          'ecart': _delta(g.value.delta),
          if (g.value.fragile) 'fragile': true,
        },
    ];
  }

  /// Semaine d'un combat, par son lundi (AAAA-MM-JJ) : l'ordre alphabétique est l'ordre du temps.
  static String? _week(Object? unix) {
    if (unix is! num) return null;
    final d = DateTime.fromMillisecondsSinceEpoch(unix.toInt() * 1000)
        .toLocal();
    final monday = DateTime(d.year, d.month, d.day - (d.weekday - 1));
    return 'sem. du ${monday.toIso8601String().substring(0, 10)}';
  }

  static String _pct(double v) => '${(v * 100).round()} %';
  static String _delta(double? v) => v == null
      ? '?'
      : '${v >= 0 ? '+' : ''}${(v * 100).toStringAsFixed(1)} pts';
}

/// Bouton de décryptage par Claude et dernier décryptage du périmètre. Un appel par clic, après confirmation.
class _Decryptage extends StatefulWidget {
  const _Decryptage({required this.scope, required this.tables});

  final String scope;
  final Map<String, Object?> Function() tables;

  @override
  State<_Decryptage> createState() => _DecryptageState();
}

class _DecryptageState extends State<_Decryptage> {
  final _busy = ValueNotifier(false);

  Future<void> _run() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Décrypter avec Claude ?'),
        content: Text(
          'Envoie les tableaux de « ${widget.scope} » (tous critères) à Claude. '
          'Un appel facturé sur ta clé Claude (quelques centimes), plafonné à 20 par jour.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Décrypter'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _busy.value = true;
    try {
      await callServer('explainStats', {
        'scope': widget.scope,
        'tables': widget.tables(),
      }, const Duration(minutes: 5));
    } on ServerException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: StreamBuilder(
          // Pas de tri côté serveur (pas d'index composite) : peu d'analyses par périmètre.
          stream: mine('analyses')
              .where('scope', isEqualTo: widget.scope)
              .snapshots(),
          builder: (context, snap) {
            final docs = [...?snap.data?.docs.map((d) => d.data())]
              ..sort(
                (a, b) =>
                    ((b['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ??
                            0)
                        .compareTo(
                          (a['createdAt'] as Timestamp?)
                                  ?.millisecondsSinceEpoch ??
                              0,
                        ),
              );
            final last = docs.firstOrNull;
            final date = (last?['createdAt'] as Timestamp?)?.toDate().toLocal();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        last == null
                            ? 'Aucun décryptage pour ce périmètre.'
                            : 'Décryptage Claude du ${date == null ? '…' : '${date.day}/${date.month} ${date.hour}h${date.minute.toString().padLeft(2, '0')}'}',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    ValueListenableBuilder(
                      valueListenable: _busy,
                      builder: (_, busy, _) => FilledButton.tonalIcon(
                        onPressed: busy ? null : _run,
                        icon: busy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.auto_awesome),
                        label: Text(
                          busy ? 'Analyse…' : 'Décrypter avec Claude',
                        ),
                      ),
                    ),
                  ],
                ),
                if (snap.hasError)
                  EtatErreur(
                    'Lecture des décryptages impossible.',
                    detail: snap.error,
                  ),
                if (last != null) ...[
                  const SizedBox(height: 8),
                  SelectableText(last['text'] as String? ?? ''),
                  if (last['truncated'] == true)
                    Text(
                      'Réponse tronquée.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
