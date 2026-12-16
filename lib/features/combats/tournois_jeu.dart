import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import 'fight_tile.dart';
import 'lecteur_combat_page.dart';

/// Vue « Tournois du jeu » de l'onglet « Tournois » : les tournois quotidiens de chaque poireau, de chaque éleveur et de
/// chaque composition d'équipe (`classicTournaments`, gardés par la synchro des comptes : Leek Wars n'en rend que les 6 ou 7
/// derniers). Un tournoi a 5 tours : on trace le nombre de tours gagnés, donc le stade atteint. La liste des tournois ouvre
/// les combats de chacun, à revoir dans le lecteur officiel (`classicTournamentFights`, puis `fightForPlayer` avec `jeu`).

const stadesTournoi = [
  'Seizièmes',
  'Huitièmes',
  'Quarts',
  'Demi-finales',
  'Finale',
  'Vainqueur',
];
const _stadesCourts = ['16es', '8es', 'Quarts', 'Demi', 'Finale', 'Gagné'];

/// Bilan d'une entité sur ses tournois terminés : nombre, tours gagnés en moyenne, meilleur stade.
({int n, double moyenne, int meilleur}) bilanTournois(
  Iterable<Map<String, dynamic>> lignes,
) {
  var n = 0, somme = 0, meilleur = 0;
  for (final l in lignes) {
    final w = l['wins'];
    if (l['done'] != true || w is! int) continue;
    n++;
    somme += w;
    if (w > meilleur) meilleur = w;
  }
  return (n: n, moyenne: n == 0 ? 0 : somme / n, meilleur: meilleur);
}

String _jour(int secondes) {
  final d = DateTime.fromMillisecondsSinceEpoch(secondes * 1000);
  return '${d.day}/${d.month}';
}

class TournoisJeu extends StatefulWidget {
  const TournoisJeu({super.key});

  @override
  State<TournoisJeu> createState() => _TournoisJeuState();
}

class _TournoisJeuState extends State<TournoisJeu> {
  String _type = 'solo';
  int _essai = 0;

  static const _types = {
    'solo': 'Poireaux',
    'farmer': 'Éleveurs',
    'team': 'Équipe',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder(
      key: ValueKey(_essai),
      stream: mine('classicTournaments').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return EtatErreur(
            'Tournois du jeu indisponibles.',
            detail: snap.error,
            onRetry: () => setState(() => _essai++),
          );
        }
        if (!snap.hasData) {
          return const EtatChargement(message: 'Chargement des tournois…');
        }
        final toutes = [
          for (final d in snap.data!.docs) {...d.data(), '_doc': d.id},
        ];
        final lignes =
            toutes
                .where(
                  (l) =>
                      l['kind'] == _type &&
                      l['date'] is int &&
                      l['wins'] is int &&
                      l['entityId'] is int,
                )
                .toList()
              ..sort((a, b) => (a['date'] as int).compareTo(b['date'] as int));
        final noms = <int, String>{
          for (final l in lignes)
            l['entityId'] as int: '${l['entityName'] ?? l['entityId']}',
        };
        final ordre = noms.keys.toList()
          ..sort((a, b) => noms[a]!.compareTo(noms[b]!));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Tournois du jeu',
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tournois quotidiens des poireaux, des éleveurs et de l\'équipe. Leek Wars n\'en montre que les '
                      'derniers : HQ les garde à chaque synchro, l\'historique se construit donc jour après jour.',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final t in _types.entries)
                  ChoiceChip(
                    label: Text(t.value),
                    selected: _type == t.key,
                    onSelected: (_) => setState(() => _type = t.key),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (toutes.isEmpty)
              const EtatVide(
                'Pas encore de tournoi relevé : lance une synchro (bouton en haut de l\'écran).',
              )
            else if (lignes.isEmpty)
              EtatVide(
                'Aucun tournoi ${_types[_type]!.toLowerCase()} relevé : change de type.',
              )
            else ...[
              _graphique(lignes, noms, ordre),
              _bilan(lignes, noms, ordre),
              _liste(lignes),
            ],
          ],
        );
      },
    );
  }

  Color _couleur(List<int> ordre, int id) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    final c = [
      scheme.primary,
      scheme.tertiary,
      lw.gold,
      scheme.error,
      lw.link,
      scheme.secondary,
      lw.greenText,
    ];
    return c[ordre.indexOf(id) % c.length];
  }

  Widget _graphique(
    List<Map<String, dynamic>> lignes,
    Map<int, String> noms,
    List<int> ordre,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall!;
    // Abscisse : le jour du tournoi, compté depuis le premier relevé.
    final debut = lignes.first['date'] as int;
    double x(Map<String, dynamic> l) => ((l['date'] as int) - debut) / 86400;
    final series = [
      for (final id in ordre)
        (id, lignes.where((l) => l['entityId'] == id).toList()),
    ];
    final maxX = x(lignes.last);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Stade atteint par tournoi · ${_types[_type]}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            Text(
              'Plus haut = plus loin dans le tournoi (32 inscrits, 5 tours). Touche un point pour le détail.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 240,
              child: LineChart(
                LineChartData(
                  minX: -0.5,
                  maxX: maxX + 0.5,
                  minY: 0,
                  maxY: 5,
                  gridData: const FlGridData(drawVerticalLine: false),
                  borderData: FlBorderData(show: false),
                  lineBarsData: [
                    for (final (id, pts) in series)
                      LineChartBarData(
                        spots: [
                          for (final l in pts)
                            FlSpot(x(l), (l['wins'] as int).toDouble()),
                        ],
                        color: _couleur(ordre, id),
                        barWidth: 2,
                        dotData: FlDotData(
                          getDotPainter: (_, _, _, _) =>
                              ordre.indexOf(id).isEven
                              ? FlDotCirclePainter(
                                  radius: 4,
                                  color: _couleur(ordre, id),
                                  strokeWidth: 0,
                                )
                              : FlDotSquarePainter(
                                  size: 8,
                                  color: _couleur(ordre, id),
                                  strokeWidth: 0,
                                ),
                        ),
                      ),
                  ],
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(),
                    rightTitles: const AxisTitles(),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 52,
                        interval: 1,
                        getTitlesWidget: (v, meta) => SideTitleWidget(
                          meta: meta,
                          child: Text(
                            v == v.roundToDouble() && v >= 0 && v <= 5
                                ? _stadesCourts[v.toInt()]
                                : '',
                            style: small,
                          ),
                        ),
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 24,
                        interval: maxX <= 7 ? 1 : (maxX / 6).ceilToDouble(),
                        getTitlesWidget: (v, meta) => SideTitleWidget(
                          meta: meta,
                          child: Text(
                            v < 0 || v > maxX + 0.01
                                ? ''
                                : _jour(debut + (v * 86400).round()),
                            style: small,
                          ),
                        ),
                      ),
                    ),
                  ),
                  lineTouchData: LineTouchData(
                    touchTooltipData: LineTouchTooltipData(
                      getTooltipColor: (_) => scheme.surfaceContainerHigh,
                      fitInsideHorizontally: true,
                      fitInsideVertically: true,
                      getTooltipItems: (spots) => [
                        for (final s in spots)
                          () {
                            final (id, pts) = series[s.barIndex];
                            final l = pts[s.spotIndex];
                            return LineTooltipItem(
                              '${noms[id]} · ${_jour(l['date'] as int)} : '
                              '${l['done'] == true ? (l['wins'] == 5 ? 'vainqueur' : 'sorti en ${stadesTournoi[l['wins'] as int].toLowerCase()}') : 'en cours, ${l['wins']} tours gagnés'}',
                              small.copyWith(color: _couleur(ordre, id)),
                            );
                          }(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                for (final id in ordre)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: _couleur(ordre, id),
                          shape: ordre.indexOf(id).isEven
                              ? BoxShape.circle
                              : BoxShape.rectangle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(noms[id]!),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _bilan(
    List<Map<String, dynamic>> lignes,
    Map<int, String> noms,
    List<int> ordre,
  ) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Bilan des tournois terminés',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          for (final id in ordre)
            () {
              final b = bilanTournois(lignes.where((l) => l['entityId'] == id));
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  b.n == 0
                      ? '${noms[id]} : aucun tournoi terminé'
                      : '${noms[id]} : ${b.n} tournoi${b.n > 1 ? 's' : ''}, '
                            '${b.moyenne.toStringAsFixed(1).replaceAll('.', ',')} tours gagnés en moyenne, '
                            'meilleur stade : ${stadesTournoi[b.meilleur].toLowerCase()}',
                ),
              );
            }(),
        ],
      ),
    ),
  );

  /// Les tournois relevés, du plus récent au plus ancien : un appui montre leurs combats, à revoir dans le lecteur.
  Widget _liste(List<Map<String, dynamic>> lignes) {
    final recents = lignes.reversed.take(60).toList();
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text(
                'Revoir les combats d\'un tournoi',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            for (final l in recents)
              ListTile(
                dense: true,
                leading: const Icon(Icons.play_circle_outline),
                title: Text('${l['entityName'] ?? l['entityId']}'),
                subtitle: Text(
                  '${_jour(l['date'] as int)} · '
                  '${l['done'] == true ? (l['wins'] == 5 ? 'vainqueur' : 'sorti en ${stadesTournoi[l['wins'] as int].toLowerCase()}') : 'en cours, ${l['wins']} tours gagnés'}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showModalBottomSheet<void>(
                  context: context,
                  showDragHandle: true,
                  isScrollControlled: true,
                  builder: (_) => _CombatsDuTournoi(l),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Combats d'un tournoi du jeu, un par tour joué ; un appui ouvre le combat dans le lecteur officiel.
class _CombatsDuTournoi extends StatefulWidget {
  const _CombatsDuTournoi(this.tournoi);

  final Map<String, dynamic> tournoi;

  @override
  State<_CombatsDuTournoi> createState() => _CombatsDuTournoiState();
}

class _CombatsDuTournoiState extends State<_CombatsDuTournoi> {
  List<Map>? _combats;
  Object? _erreur;

  @override
  void initState() {
    super.initState();
    _charger();
  }

  Future<void> _charger() async {
    setState(() {
      _erreur = null;
      _combats = null;
    });
    try {
      final r = await callServer('classicTournamentFights', {
        'docId': widget.tournoi['_doc'],
      });
      final liste = [
        for (final f in ((r as Map?)?['fights'] as List?) ?? const [])
          if (f is Map) f,
      ];
      if (mounted) setState(() => _combats = liste);
    } catch (e) {
      if (mounted) setState(() => _erreur = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tournoi;
    final combats = _combats;
    final lw = LwColors.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Tournoi de ${t['entityName'] ?? t['entityId']} · ${_jour(t['date'] as int)}',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            if (_erreur != null)
              EtatErreur(
                'Combats du tournoi illisibles.',
                detail: _erreur,
                onRetry: _charger,
              )
            else if (combats == null)
              const EtatChargement(message: 'Lecture du tournoi…')
            else if (combats.isEmpty)
              const EtatVide('Aucun combat trouvé dans ce tournoi.')
            else
              for (final f in combats)
                () {
                  final style = lw.result(f['result']);
                  final (icon, label) = resultLabel(f['result']);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Material(
                      color: style.background,
                      child: ListTile(
                        leading: Icon(icon, color: style.text),
                        title: Text(
                          '${f['stage'] ?? 'Tour ${(f['round'] as int? ?? 0) + 1}'} · $label',
                        ),
                        subtitle: Text(
                          '${f['opponent'] != null ? 'contre ${f['opponent']} · ' : ''}combat ${f['fightId']}',
                        ),
                        trailing: const Icon(Icons.play_arrow),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => LecteurCombatPage({
                              'id': f['fightId'],
                              'jeu': true,
                            }),
                          ),
                        ),
                      ),
                    ),
                  );
                }(),
          ],
        ),
      ),
    );
  }
}
