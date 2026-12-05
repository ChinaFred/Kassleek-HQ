import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../../core/versions.dart';
import 'analyse_combat_page.dart';
import 'fight_tile.dart';
import 'indicateurs.dart';
import 'test_sheet.dart';

/// Série en attente ou en cours de jeu côté serveur.
bool serieEnCours(Map s) => s['status'] == 'queued' || s['status'] == 'running';

/// « 7 V · 2 N · 1 D » d'une série.
String bilanSerie(Map s) =>
    '${s['wins'] ?? 0} V · ${s['draws'] ?? 0} N · ${s['losses'] ?? 0} D';

/// Version courte de l'IA d'une série : « v20 », le commit, ou null.
String? versionCourte(Map? v) {
  if (v == null) return null;
  final n = v['number'];
  return n is num ? 'v$n' : v['commit'] as String?;
}

/// Ligne d'une série : « Kassbi · 10 contre robots · v20 · 7 V 2 N 1 D · 1 coupure ».
String resumeSerie(Map s) {
  final cuts = (s['cuts'] as num?) ?? 0;
  final played = (s['played'] as num?) ?? 0;
  return [
    '${s['label']}',
    '${s['count']} contre robots',
    ?versionCourte(s['aiVersion'] as Map?),
    if (played > 0)
      '${s['wins'] ?? 0} V ${s['draws'] ?? 0} N ${s['losses'] ?? 0} D',
    if (cuts > 0) '$cuts coupure${cuts == 1 ? '' : 's'}',
    if (serieEnCours(s)) 'en cours $played/${s['count']}',
    if (s['status'] == 'error' || s['status'] == 'stopped') 'arrêtée',
  ].join(' · ');
}

/// Paramètres de `startTestSeries` qui rejouent une série (même cible, mêmes options), pour `count` combats.
Map<String, dynamic> memeSerie(Map s, int count) {
  final o = (s['options'] as Map?) ?? {};
  return {
    'kind': s['kind'],
    'leekId': s['leekId'],
    'farmerId': s['farmerId'],
    'compositionId': s['compositionId'],
    'count': count,
    'bot': o['bot'],
    'botAi': o['botAi'],
    'seed': o['seed'],
  };
}

/// Une série de combats de test : progression, bilan, combats joués (appui : analyse du combat).
class TestSeriesPage extends StatefulWidget {
  const TestSeriesPage({super.key, required this.id});
  final String id;

  @override
  State<TestSeriesPage> createState() => _TestSeriesPageState();
}

class _TestSeriesPageState extends State<TestSeriesPage> {
  bool _busy = false;

  /// Incrémenté par « Réessayer » : recrée les flux Firestore après une erreur.
  int _essai = 0;

  Future<void> _relancer(Map s, int count) async {
    setState(() => _busy = true);
    try {
      final id = await lancerSerie(memeSerie(s, count));
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => TestSeriesPage(id: id)),
      );
    } on ServerException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Lancement : $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Série de test')),
      body: StreamBuilder(
        key: ValueKey(_essai),
        stream: FirebaseFirestore.instance
            .doc('testSeries/${widget.id}')
            .snapshots(),
        builder: (context, snap) {
          if (snap.hasError) {
            return EtatErreur(
              'Lecture de la série impossible.',
              detail: snap.error,
              onRetry: () => setState(() => _essai++),
            );
          }
          if (!snap.hasData) return const EtatChargement();
          final s = snap.data!.data();
          if (s == null) return const EtatVide('Série introuvable.');
          final bilan = _bilan(context, s);
          final combats = _combats(context);
          return LayoutBuilder(
            builder: (context, c) {
              final wide = c.maxWidth >= largeurDeuxColonnes;
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: largeurLectureMax,
                      ),
                      child: wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: bilan),
                                const SizedBox(width: 24),
                                Expanded(child: combats),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                bilan,
                                const SizedBox(height: 16),
                                combats,
                              ],
                            ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  /// En-tête (qui, version, adversaire, options, date), progression ou arrêt, bilan, relance.
  Widget _bilan(BuildContext context, Map<String, dynamic> s) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lw = LwColors.of(context);
    final o = (s['options'] as Map?) ?? {};
    final count = (s['count'] as num?)?.toInt() ?? 0;
    final played = (s['played'] as num?)?.toInt() ?? 0;
    final adversaire = s['kind'] == 'solo'
        ? (o['bot'] == null
              ? 'Robots à tour de rôle'
              : 'Robot ${robots[o['bot']] ?? o['bot']}')
        : 'Robots tirés au hasard';
    final created = (s['createdAt'] as Timestamp?)?.toDate().toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final arretee = s['status'] == 'error' || s['status'] == 'stopped';
    Widget ligne(String t, [Color? color]) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(t, style: TextStyle(color: color)),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${s['label']}', style: theme.textTheme.titleLarge),
            ligne(
              s['aiVersion'] == null
                  ? 'Version de l\'IA : lue au premier combat'
                  : 'IA : ${versionIa(s['aiVersion'] as Map?)}',
              scheme.onSurfaceVariant,
            ),
            ligne(
              [
                adversaire,
                if (o['ai'] is String)
                  'IA de test ${(o['ai'] as String).replaceAll(RegExp(r'^Tests/(Test_)?|\.ts$'), '').replaceAll('_', ' ')}',
                'IA des robots ${botAiLabels[o['botAi']] ?? 'Lambda'}',
                o['seed'] == null ? 'graine au hasard' : 'graine ${o['seed']}',
                if (created != null)
                  '${two(created.day)}/${two(created.month)} ${two(created.hour)}h${two(created.minute)}',
              ].join(' · '),
              scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            if (serieEnCours(s)) ...[
              LinearProgressIndicator(
                value: count == 0 ? null : played / count,
              ),
              ligne('$played / $count combats joués'),
              ligne(
                'Tu peux quitter cet écran : la série continue.',
                scheme.onSurfaceVariant,
              ),
            ],
            if (arretee) ...[
              ligne(
                'Série arrêtée au combat ${played + 1} : ${s['stoppedBy'] ?? 'motif inconnu'}. '
                '$played combat${played == 1 ? '' : 's'} joué${played == 1 ? '' : 's'}.',
                scheme.error,
              ),
              if (count > played)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _relancer(s, count - played),
                    child: Text('Lancer les ${count - played} restants'),
                  ),
                ),
            ],
            const SizedBox(height: 12),
            Text('Bilan', style: theme.textTheme.titleMedium),
            Wrap(
              spacing: 12,
              children: [
                Text(
                  '${s['wins'] ?? 0} V',
                  style: TextStyle(
                    color: lw.winText,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  '${s['draws'] ?? 0} N',
                  style: TextStyle(color: lw.draw, fontWeight: FontWeight.bold),
                ),
                Text(
                  '${s['losses'] ?? 0} D',
                  style: TextStyle(
                    color: lw.lossText,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            ligne('Coupures : ${s['cuts'] ?? 0}'),
            ligne('Erreurs de l\'IA : ${s['errors'] ?? 0}'),
            ligne(
              'Opérations par tour (max) : ${s['opsMaxTurn'] == null ? 'inconnues' : nombre(s['opsMaxTurn'])}',
            ),
            if (!serieEnCours(s)) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                icon: const Icon(Icons.replay),
                label: const Text('Relancer la même série'),
                onPressed: _busy ? null : () => _relancer(s, count),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Combats joués, dans l'ordre de la série.
  Widget _combats(BuildContext context) => StreamBuilder(
    key: ValueKey(_essai),
    stream: mine('testFights')
        .where('seriesId', isEqualTo: widget.id)
        .snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur(
          'Lecture des combats de test impossible.',
          detail: snap.error,
          onRetry: () => setState(() => _essai++),
        );
      }
      if (!snap.hasData) return const EtatChargement();
      final fights = snap.data!.docs.map((d) => d.data()).toList()
        ..sort(
          (a, b) =>
              ((a['index'] as num?) ?? 0).compareTo((b['index'] as num?) ?? 0),
        );
      if (fights.isEmpty) {
        return const EtatVide('Aucun combat joué pour l\'instant.');
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final f in fights)
            FightTile(
              f,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ValueListenableBuilder(
                    valueListenable: catalog,
                    builder: (_, cat, _) => AnalyseCombatPage(f, catalog: cat),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
