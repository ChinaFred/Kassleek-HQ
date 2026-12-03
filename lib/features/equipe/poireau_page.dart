import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/items.dart';

/// Fiche d'un poireau : caractéristiques et équipement.
class PoireauPage extends StatelessWidget {
  const PoireauPage({super.key, required this.leekId});
  final int leekId;

  static const _labels = {
    'life': 'Vie',
    'strength': 'Force',
    'wisdom': 'Sagesse',
    'agility': 'Agilité',
    'resistance': 'Résistance',
    'science': 'Science',
    'magic': 'Magie',
    'frequency': 'Fréquence',
    'tp': 'PT',
    'mp': 'PM',
    'cores': 'Cœurs',
    'ram': 'RAM',
  };

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      stream: FirebaseFirestore.instance.doc('leeks/$leekId').snapshots(),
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
          appBar: AppBar(title: Text(l['name'] as String)),
          body: StreamBuilder(
            stream: catalogStream,
            builder: (context, catSnap) {
              final cat = catSnap.data ?? {};
              Widget items(String kind, List list, int? max) {
                final title = kind == 'weapon' ? 'Armes' : 'Puces';
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$title (${list.length}${max == null ? '' : ' / $max'})',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final t in list)
                          ItemImage(
                            kind: kind,
                            name:
                                (cat['${kind}_$t'] as Map?)?['name']
                                    as String? ??
                                '#$t',
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                );
              }

              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    '${l['farmerName']}${l['teamName'] == null ? '' : ' · équipe ${l['teamName']}'}',
                  ),
                  Text(
                    'Niveau ${l['level']} · talent ${l['talent']} · ${l['victories']} V / ${l['draws']} N / ${l['defeats']} D',
                  ),
                  const SizedBox(height: 16),
                  items(
                    'weapon',
                    l['weapons'] as List,
                    l['maxWeapons'] as int?,
                  ),
                  items('chip', l['chips'] as List, l['maxChips'] as int?),
                  Text(
                    'Caractéristiques',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final e in _labels.entries)
                        Chip(label: Text('${e.value} ${stats[e.key] ?? '?'}')),
                    ],
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
