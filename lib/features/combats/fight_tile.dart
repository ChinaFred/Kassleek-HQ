import 'package:material_ui/material_ui.dart';

import '../../core/items.dart';

const _types = {0: 'solo', 1: 'fermier', 2: 'équipe', 3: 'battle royale'};

/// Une ligne de combat (résultat, camps, durée). Un appui ouvre le détail.
class FightTile extends StatelessWidget {
  const FightTile(this.f, {super.key});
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
    final (icon, color, label) = resultStyle(f['result'], scheme);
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
        'contre ${side(f['them'] as List?)} · ${f['duration'] ?? '?'} tours · ${_date(f['date'])}',
      ),
      onTap: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => FightDetail(f),
      ),
    );
  }
}

(IconData, Color, String) resultStyle(Object? result, ColorScheme scheme) =>
    switch (result) {
      'win' => (Icons.emoji_events, Colors.green, 'Victoire'),
      'loss' => (Icons.close, scheme.error, 'Défaite'),
      _ => (Icons.drag_handle, scheme.outline, 'Nul'),
    };

String _date(Object? unix) {
  if (unix is! num) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(unix.toInt() * 1000).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)} ${two(d.hour)}h${two(d.minute)}';
}

/// Détail d'un combat, sans rejeu : les deux camps avec niveau, talent avant combat, caractéristiques et
/// équipement au moment du combat, et l'adresse du combat sur Leek Wars.
class FightDetail extends StatelessWidget {
  const FightDetail(this.f, {super.key});
  final Map<String, dynamic> f;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (icon, color, label) = resultStyle(f['result'], theme.colorScheme);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      maxChildSize: 0.95,
      builder: (context, scroll) => StreamBuilder(
        stream: catalogStream,
        builder: (context, catSnap) {
          final cat = catSnap.data ?? {};
          String names(Map? eq, String kind) =>
              ((eq?['${kind}s'] as List?) ?? [])
                  .map((i) => (cat['${kind}_$i'] as Map?)?['name'] ?? '#$i')
                  .join(', ');
          Widget leek(Map x) {
            final stats = (x['stats'] as Map?) ?? {};
            final eq = x['equipment'] as Map?;
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${x['name']} · niveau ${x['level']} · talent ${x['talent'] ?? '?'}',
                      style: theme.textTheme.titleSmall,
                    ),
                    if (stats.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          [
                            for (final e in statLabels.entries)
                              if (stats[e.key] != null)
                                '${e.value} ${stats[e.key]}',
                          ].join(' · '),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    if (eq != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Armes : ${names(eq, 'weapon').isEmpty ? 'aucune' : names(eq, 'weapon')}',
                      ),
                      Text(
                        'Puces : ${names(eq, 'chip').isEmpty ? 'aucune' : names(eq, 'chip')}',
                      ),
                    ] else
                      Text(
                        'Équipement non enregistré pour ce combat.',
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
            );
          }

          final us = ((f['us'] as List?) ?? []).cast<Map>();
          final them = ((f['them'] as List?) ?? []).cast<Map>();
          final version = f['aiVersion'] as Map?;
          return ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Row(
                children: [
                  Icon(icon, color: color),
                  const SizedBox(width: 8),
                  Text(label, style: theme.textTheme.titleLarge),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                [
                  _types[f['type']] ?? 'type ${f['type']}',
                  if (f['duration'] != null) '${f['duration']} tours',
                  _date(f['date']),
                ].where((s) => s.isNotEmpty).join(' · '),
              ),
              if (version != null)
                Text(
                  'IA : ${version['commit']} · ${version['version'] ?? version['subject'] ?? ''}',
                  style: theme.textTheme.bodySmall,
                ),
              SelectableText(
                'https://leekwars.com/fight/${f['id']}',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Text('Nous', style: theme.textTheme.titleMedium),
              for (final x in us) leek(x),
              const SizedBox(height: 12),
              Text('Adversaires', style: theme.textTheme.titleMedium),
              for (final x in them) leek(x),
            ],
          );
        },
      ),
    );
  }
}
