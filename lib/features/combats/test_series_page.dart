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

/// Ligne d'une série : « Kassbi · 10 contre robots · v20 · 7 V 2 N 1 D ». Ses coupures : `coupuresSerieTexte`.
String resumeSerie(Map s) {
  final played = (s['played'] as num?) ?? 0;
  return [
    '${s['label']}',
    '${s['count']} contre robots',
    ?versionCourte(s['aiVersion'] as Map?),
    if (played > 0)
      '${s['wins'] ?? 0} V ${s['draws'] ?? 0} N ${s['losses'] ?? 0} D',
    if (serieEnCours(s)) 'en cours $played/${s['count']}',
    if (s['status'] == 'error' || s['status'] == 'stopped') 'arrêtée',
  ].join(' · ');
}

/// Coupures d'une série : coupures du jeu (tours perdus) et recherches écourtées (l'IA tient son budget, normal),
/// totaux sur ses combats. Une série d'avant la distinction n'a que `cuts` (combats avec une coupure, sans
/// distinction) : rendu dans `nonDistinguees`, null sinon.
typedef CoupuresSerie = ({int jeu, int ecourtees, int? nonDistinguees});

CoupuresSerie coupuresSerie(Map s) {
  final jeu = s['gameCuts'], ecourtees = s['searchCuts'];
  if (jeu is num || ecourtees is num) {
    return (
      jeu: (jeu as num?)?.toInt() ?? 0,
      ecourtees: (ecourtees as num?)?.toInt() ?? 0,
      nonDistinguees: null,
    );
  }
  return (
    jeu: 0,
    ecourtees: 0,
    nonDistinguees: (s['cuts'] as num?)?.toInt() ?? 0,
  );
}

/// Coupures d'une série en une ligne : coupures du jeu en couleur d'alerte, recherches écourtées et ancien total en gris.
/// `compact` (liste des séries) : seulement les comptes non nuls, null s'il n'y en a aucun.
Widget? coupuresSerieTexte(
  BuildContext context,
  Map s, {
  bool compact = false,
}) {
  final theme = Theme.of(context);
  final lw = LwColors.of(context);
  final grey = TextStyle(color: theme.colorScheme.onSurfaceVariant);
  final c = coupuresSerie(s);
  String pl(int n, String mot) => n > 1 ? '${mot}s' : mot;
  final n = c.nonDistinguees;
  final spans = n != null
      ? [
          if (n > 0 || !compact)
            TextSpan(
              text:
                  '$n ${pl(n, 'combat')} avec coupure (non distinguée : série d\'avant la distinction)',
              style: grey,
            ),
        ]
      : [
          if (c.jeu > 0 || !compact)
            TextSpan(
              text:
                  '${c.jeu} ${pl(c.jeu, 'coupure')} du jeu (${pl(c.jeu, 'tour')} ${pl(c.jeu, 'perdu')})',
              style: c.jeu > 0
                  ? TextStyle(color: lw.lossText, fontWeight: FontWeight.bold)
                  : grey,
            ),
          if (c.ecourtees > 0 || !compact)
            TextSpan(
              text:
                  '${c.ecourtees} ${pl(c.ecourtees, 'recherche')} ${pl(c.ecourtees, 'écourtée')}',
              style: grey,
            ),
        ];
  if (spans.isEmpty) return null;
  return Text.rich(
    TextSpan(
      children: [
        for (var i = 0; i < spans.length; i++) ...[
          if (i > 0) TextSpan(text: ' · ', style: grey),
          spans[i],
        ],
      ],
    ),
  );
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
    'ai': o['ai'],
    'opponent': o['opponent'],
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
    final adversaire = o['opponent'] != null
        ? 'Contre ton poireau ${o['opponentName'] ?? o['opponent']}'
        : s['kind'] == 'solo'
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
                  'IA de test ${nomIaTest(o['ai'] as String)}',
                o['opponent'] != null
                    ? 'IA de l\'adversaire : ${o['botAi'] is String && (o['botAi'] as String).startsWith('Tests/') ? 'test ${nomIaTest(o['botAi'] as String)}' : 'la sienne'}'
                    : 'IA des robots ${nomIaRobots(o['botAi'])}',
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
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: coupuresSerieTexte(context, s),
            ),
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
            FightTile(f, onTap: () => _ouvrirAnalyse(context, f)),
        ],
      );
    },
  );
}

/// Ouvre l'analyse d'un combat de test ; contre un de nos poireaux, demande d'abord quel camp analyser (les deux
/// journaux sont rangés).
Future<void> _ouvrirAnalyse(BuildContext context, Map f) async {
  final adversaire = f['opponent'] as Map?;
  var cote = false;
  if (adversaire != null) {
    final nous = ((f['usNames'] as List?) ?? const []).join(', ');
    final choix = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: Text('Journal de $nous'),
              subtitle: const Text('Le poireau testé'),
              onTap: () => Navigator.pop(ctx, false),
            ),
            ListTile(
              leading: const Icon(Icons.person),
              title: Text('Journal de ${adversaire['name']}'),
              subtitle: const Text('L\'adversaire'),
              onTap: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      ),
    );
    if (choix == null) return;
    cote = choix;
  }
  if (!context.mounted) return;
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ValueListenableBuilder(
        valueListenable: catalog,
        builder: (_, cat, _) =>
            AnalyseCombatPage(f, catalog: cat, adversaire: cote),
      ),
    ),
  );
}
