import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/server.dart';
import '../../core/theme.dart';

/// Vue « Évolution » de l'onglet « Tournois » : nos classements du tournoi d'IA de Leek Wars, semaine après semaine
/// (`aiTournamentResults` et `aiTournamentGeneral`, relevés par `syncAiTournamentResults`). Tout se lit dans Firestore :
/// changer de filtre ne demande rien à Leek Wars ; le relevé est un bouton.

const modesTournoi = {
  1: 'Solo',
  2: 'Éleveur',
  3: 'Battle royale',
  4: 'Équipe',
  5: 'Guerre',
};

/// Mesures du graphique du classement final.
enum MesureTournoi { rang, score, talent }

/// Une manche d'un mode, dans l'ordre du temps, avec la ligne de chaque compte par nuit (`nuits[nuit][fermier]`).
class MancheTournoi {
  MancheTournoi(this.id, this.semaine, this.numero);
  final int id;
  final String semaine;
  final int numero;
  final Map<int, Map<int, Map<String, dynamic>>> nuits = {};

  /// Ligne du classement final (nuit 4) d'un compte, null s'il n'y figure pas.
  Map<String, dynamic>? finale(int fermier) => nuits[4]?[fermier];
}

/// Manches d'un mode, de la plus ancienne à la plus récente, depuis les lignes de `aiTournamentResults`.
List<MancheTournoi> manchesDe(Iterable<Map<String, dynamic>> lignes, int mode) {
  final parId = <int, MancheTournoi>{};
  for (final l in lignes) {
    final id = l['roundId'], nuit = l['night'], fermier = l['farmerId'];
    if (l['mode'] != mode || l['absent'] == true) continue;
    if (id is! int || nuit is! int || fermier is! int) continue;
    if (l['position'] is! int) continue;
    final m = parId.putIfAbsent(
      id,
      () => MancheTournoi(
        id,
        '${l['week'] ?? ''}',
        l['round'] is int ? l['round'] as int : 0,
      ),
    );
    m.nuits.putIfAbsent(nuit, () => {})[fermier] = l;
  }
  return parId.values.toList()..sort((a, b) {
    final s = a.semaine.compareTo(b.semaine);
    return s != 0 ? s : a.id.compareTo(b.id);
  });
}

/// Part des participants classés derrière nous, de 0 à 100 (100 = premier) : 12e sur 150 et 12e sur 170 ne se valent
/// pas, le rang brut ne se compare pas d'une semaine à l'autre. Null sans nombre de participants.
double? devanceDe(Map<String, dynamic> l) {
  final p = l['position'], n = l['participants'];
  if (p is! int || n is! int || n < 2 || p < 1) return null;
  return (100 * (n - p) / (n - 1)).clamp(0, 100).toDouble();
}

/// Valeur tracée pour une ligne de classement selon la mesure.
double? valeurDe(Map<String, dynamic> l, MesureTournoi m) => switch (m) {
  MesureTournoi.rang => devanceDe(l),
  MesureTournoi.score => l['score'] is num ? (l['score'] as num) * 100.0 : null,
  MesureTournoi.talent =>
    l['talent'] is num ? (l['talent'] as num).toDouble() : null,
};

/// « 7 déc. » depuis « 2026-12-07 ».
String jourCourt(String semaine) {
  const mois = [
    'janv.',
    'févr.',
    'mars',
    'avr.',
    'mai',
    'juin',
    'juil.',
    'août',
    'sept.',
    'oct.',
    'nov.',
    'déc.',
  ];
  final d = DateTime.tryParse(semaine);
  return d == null ? semaine : '${d.day} ${mois[d.month - 1]}';
}

String rangTexte(Object? position, Object? participants) =>
    '${position == 1 ? '1er' : '${position}e'}${participants is int ? ' sur $participants' : ''}';

class TournoisEvolution extends StatefulWidget {
  const TournoisEvolution({super.key});

  @override
  State<TournoisEvolution> createState() => _TournoisEvolutionState();
}

class _TournoisEvolutionState extends State<TournoisEvolution> {
  int _mode = 1;
  int? _compte;
  MesureTournoi _mesure = MesureTournoi.rang;
  bool _busy = false;
  String? _etat;
  int _essai = 0;

  Future<void> _relever() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _etat = 'Relevé des classements en cours…';
    });
    var nuits = 0, lignes = 0;
    try {
      // Le premier relevé lit toutes les semaines depuis la première : appels courts, repris tant qu'il en reste.
      for (var tour = 0; tour < 40; tour++) {
        final r = await callServer(
          'syncAiTournamentResults',
          const {},
          const Duration(seconds: 110),
        ) as Map;
        nuits += (r['nuits'] as int?) ?? 0;
        lignes += (r['lignes'] as int?) ?? 0;
        if (!mounted) return;
        setState(
          () => _etat = [
            '$nuits classements lus, $lignes lignes rangées, ${r['semaines'] ?? 0} semaines connues.',
            if (r['quota'] == true)
              'Leek Wars limite les lectures : reprends dans quelques minutes.',
          ].join('\n'),
        );
        if (r['more'] != true) break;
      }
    } catch (e) {
      if (mounted) setState(() => _etat = 'Relevé impossible : $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      key: ValueKey(_essai),
      stream: mine('aiTournamentResults').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return EtatErreur(
            'Résultats des tournois indisponibles.',
            detail: snap.error,
            onRetry: () => setState(() => _essai++),
          );
        }
        if (!snap.hasData) {
          return const EtatChargement(
            message: 'Chargement des résultats des tournois…',
          );
        }
        final lignes = [for (final d in snap.data!.docs) d.data()];
        final classees = lignes.where((l) => l['absent'] != true).toList();
        final comptes = <int, String>{
          for (final l in classees)
            if (l['farmerId'] is int)
              l['farmerId'] as int: '${l['farmerName'] ?? l['farmerId']}',
        };
        final ordre = comptes.keys.toList()
          ..sort((a, b) => comptes[a]!.compareTo(comptes[b]!));
        final compte = comptes.containsKey(_compte) ? _compte : null;
        final vus = compte == null ? ordre : [compte];
        final semaines = {for (final l in classees) '${l['week']}'}.length;
        final manches = manchesDe(classees, _mode);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _entete(semaines),
            const SizedBox(height: 12),
            if (classees.isEmpty)
              const EtatVide(
                'Pas encore de résultat de tournoi : lance un relevé des classements.',
              )
            else ...[
              _filtres(comptes, ordre, compte),
              const SizedBox(height: 12),
              if (manches.isEmpty)
                EtatVide(
                  'Aucune manche ${modesTournoi[_mode]} classée sur cette période : change de mode.',
                )
              else ...[
                _carteFinal(manches, comptes, ordre, vus),
                _carteTalent(manches, comptes, ordre, vus),
                _carteBilan(manches, comptes, vus),
              ],
              _General(comptes: comptes, vus: vus, essai: _essai),
            ],
          ],
        );
      },
    );
  }

  Widget _entete(int semaines) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Tournoi d\'IA · évolution',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              'Nos classements de chaque manche, gardés dans HQ semaine après semaine. '
              '${semaines == 0
                  ? ''
                  : semaines == 1
                  ? 'Une seule semaine relevée : les traits apparaîtront à la prochaine.'
                  : '$semaines semaines relevées : trop peu pour parler de tendance.'}',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.tonal(
                  onPressed: _busy ? null : _relever,
                  child: const Text('Relever les classements'),
                ),
                if (_busy)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            if (_etat != null) ...[
              const SizedBox(height: 8),
              Text(_etat!, style: TextStyle(color: scheme.onSurfaceVariant)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _filtres(
    Map<int, String> comptes,
    List<int> ordre,
    int? compte,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final m in modesTournoi.entries)
            ChoiceChip(
              label: Text(m.value),
              selected: _mode == m.key,
              onSelected: (_) => setState(() => _mode = m.key),
            ),
        ],
      ),
      if (ordre.length > 1) ...[
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            ChoiceChip(
              label: const Text('Tous les comptes'),
              selected: compte == null,
              onSelected: (_) => setState(() => _compte = null),
            ),
            for (final f in ordre)
              ChoiceChip(
                label: Text(comptes[f]!),
                selected: compte == f,
                onSelected: (_) => setState(() => _compte = f),
              ),
          ],
        ),
      ],
      if (_mode == 4 || _mode == 5)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'En ${modesTournoi[_mode]}, nos coéquipiers sont les IA d\'autres éleveurs : '
            'c\'est un résultat d\'équipe, pas un verdict sur notre IA.',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
    ],
  );

  /// Couleur et forme du point d'un compte : jamais la couleur seule.
  Color _couleur(List<int> ordre, int fermier) {
    final scheme = Theme.of(context).colorScheme;
    final c = [scheme.primary, scheme.tertiary, scheme.secondary];
    return c[ordre.indexOf(fermier) % c.length];
  }

  FlDotData _points(List<int> ordre, int fermier) => FlDotData(
    getDotPainter: (_, _, _, _) => ordre.indexOf(fermier).isEven
        ? FlDotCirclePainter(
            radius: 4,
            color: _couleur(ordre, fermier),
            strokeWidth: 0,
          )
        : FlDotSquarePainter(
            size: 8,
            color: _couleur(ordre, fermier),
            strokeWidth: 0,
          ),
  );

  Widget _legende(Map<int, String> comptes, List<int> ordre, List<int> vus) =>
      Wrap(
        spacing: 16,
        children: [
          for (final f in vus)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: _couleur(ordre, f),
                    shape: ordre.indexOf(f).isEven
                        ? BoxShape.circle
                        : BoxShape.rectangle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(comptes[f]!),
              ],
            ),
        ],
      );

  Widget _carte(String titre, String lecture, List<Widget> children) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(titre, style: const TextStyle(fontWeight: FontWeight.bold)),
          Text(
            lecture,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    ),
  );

  FlTitlesData _axes({
    required String Function(double) gauche,
    required String? Function(int) bas,
    double? pasGauche,
  }) {
    final small = Theme.of(context).textTheme.bodySmall!;
    return FlTitlesData(
      topTitles: const AxisTitles(),
      rightTitles: const AxisTitles(),
      leftTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: true,
          reservedSize: 46,
          interval: pasGauche,
          getTitlesWidget: (v, meta) => SideTitleWidget(
            meta: meta,
            child: Text(gauche(v), style: small),
          ),
        ),
      ),
      bottomTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: true,
          reservedSize: 24,
          interval: 1,
          getTitlesWidget: (v, meta) {
            final t = v == v.roundToDouble() ? bas(v.toInt()) : null;
            return SideTitleWidget(
              meta: meta,
              child: Text(t ?? '', style: small),
            );
          },
        ),
      ),
    );
  }

  /// Graphique 1 : classement final (nuit 4) de chaque manche du mode, un trait par compte.
  Widget _carteFinal(
    List<MancheTournoi> manches,
    Map<int, String> comptes,
    List<int> ordre,
    List<int> vus,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall!;
    final series = [
      for (final f in vus)
        (
          f,
          [
            for (final (i, m) in manches.indexed)
              if (m.finale(f) != null &&
                  valeurDe(m.finale(f)!, _mesure) != null)
                FlSpot(i.toDouble(), valeurDe(m.finale(f)!, _mesure)!),
          ],
        ),
    ].where((s) => s.$2.isNotEmpty).toList();
    final pct = _mesure != MesureTournoi.talent;
    return _carte(
      'Classement final par manche · ${modesTournoi[_mode]}',
      switch (_mesure) {
        MesureTournoi.rang => 'Part des participants classés derrière nous : plus haut = mieux. Touche un point pour le rang.',
        MesureTournoi.score =>
          'Score de la manche (victoires et nuls) : plus haut = mieux.',
        MesureTournoi.talent => 'Talent en fin de manche : plus haut = mieux.',
      },
      [
        Wrap(
          spacing: 8,
          children: [
            for (final (m, nom) in const [
              (MesureTournoi.rang, 'Rang'),
              (MesureTournoi.score, 'Score'),
              (MesureTournoi.talent, 'Talent'),
            ])
              ChoiceChip(
                label: Text(nom),
                selected: _mesure == m,
                onSelected: (_) => setState(() => _mesure = m),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (series.isEmpty)
          const Text('Aucun classement final pour ce choix.')
        else
          SizedBox(
            height: 220,
            child: LineChart(
              LineChartData(
                minX: -0.3,
                maxX: manches.length - 0.7,
                minY: pct ? 0 : null,
                maxY: pct ? 100 : null,
                gridData: const FlGridData(drawVerticalLine: false),
                borderData: FlBorderData(show: false),
                lineBarsData: [
                  for (final (f, spots) in series)
                    LineChartBarData(
                      spots: spots,
                      color: _couleur(ordre, f),
                      barWidth: 2,
                      dotData: _points(ordre, f),
                    ),
                ],
                titlesData: _axes(
                  gauche: (v) => pct ? '${v.round()} %' : '${v.round()}',
                  pasGauche: pct ? 25 : null,
                  bas: (i) => i >= 0 && i < manches.length
                      ? jourCourt(manches[i].semaine)
                      : null,
                ),
                lineTouchData: LineTouchData(
                  touchTooltipData: LineTouchTooltipData(
                    getTooltipColor: (_) => scheme.surfaceContainerHigh,
                    fitInsideHorizontally: true,
                    fitInsideVertically: true,
                    getTooltipItems: (spots) => [
                      for (final s in spots)
                        () {
                          final f = series[s.barIndex].$1;
                          final m = manches[s.x.round()];
                          final l = m.finale(f)!;
                          return LineTooltipItem(
                            '${comptes[f]} · manche ${m.numero} du ${jourCourt(m.semaine)}\n'
                            '${rangTexte(l['position'], l['participants'])}'
                            '${l['score'] is num ? ' · score ${((l['score'] as num) * 100).round()} %' : ''}'
                            '${l['talent'] is num ? ' · talent ${(l['talent'] as num).round()}' : ''}'
                            '${l['ai'] != null ? '\nIA ${l['ai']}' : ''}',
                            small.copyWith(color: _couleur(ordre, f)),
                          );
                        }(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 8),
        _legende(comptes, ordre, vus),
      ],
    );
  }

  /// Graphique 2 : talent nuit après nuit, toutes les manches du mode à la suite.
  Widget _carteTalent(
    List<MancheTournoi> manches,
    Map<int, String> comptes,
    List<int> ordre,
    List<int> vus,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall!;
    Map<String, dynamic>? ligne(int f, int x) =>
        manches[x ~/ 4].nuits[x % 4 + 1]?[f];
    final series = [
      for (final f in vus)
        (
          f,
          [
            for (var x = 0; x < manches.length * 4; x++)
              if (ligne(f, x)?['talent'] is num)
                FlSpot(x.toDouble(), (ligne(f, x)!['talent'] as num) * 1.0),
          ],
        ),
    ].where((s) => s.$2.isNotEmpty).toList();
    if (series.isEmpty) return const SizedBox.shrink();
    return _carte(
      'Talent nuit après nuit · ${modesTournoi[_mode]}',
      'Quatre nuits par manche ; la date marque la première nuit de chaque manche.',
      [
        SizedBox(
          height: 200,
          child: LineChart(
            LineChartData(
              minX: -0.5,
              maxX: manches.length * 4 - 0.5,
              gridData: const FlGridData(drawVerticalLine: false),
              borderData: FlBorderData(show: false),
              extraLinesData: ExtraLinesData(
                verticalLines: [
                  for (var i = 1; i < manches.length; i++)
                    VerticalLine(
                      x: i * 4 - 0.5,
                      color: scheme.outlineVariant,
                      strokeWidth: 1,
                      dashArray: [4, 4],
                    ),
                ],
              ),
              lineBarsData: [
                for (final (f, spots) in series)
                  LineChartBarData(
                    spots: spots,
                    color: _couleur(ordre, f),
                    barWidth: 2,
                    dotData: _points(ordre, f),
                  ),
              ],
              titlesData: _axes(
                gauche: (v) => '${v.round()}',
                bas: (x) => x >= 0 && x % 4 == 0 && x ~/ 4 < manches.length
                    ? jourCourt(manches[x ~/ 4].semaine)
                    : null,
              ),
              lineTouchData: LineTouchData(
                touchTooltipData: LineTouchTooltipData(
                  getTooltipColor: (_) => scheme.surfaceContainerHigh,
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                  getTooltipItems: (spots) => [
                    for (final s in spots)
                      () {
                        final f = series[s.barIndex].$1;
                        final x = s.x.round();
                        final m = manches[x ~/ 4];
                        final l = ligne(f, x)!;
                        return LineTooltipItem(
                          '${comptes[f]} · manche ${m.numero} du ${jourCourt(m.semaine)}, nuit ${x % 4 + 1}\n'
                          'talent ${s.y.round()} · ${rangTexte(l['position'], l['participants'])}',
                          small.copyWith(color: _couleur(ordre, f)),
                        );
                      }(),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        _legende(comptes, ordre, vus),
      ],
    );
  }

  /// Graphique 3 : victoires, nuls et défaites du classement final, en part des combats, une barre par compte et manche.
  Widget _carteBilan(
    List<MancheTournoi> manches,
    Map<int, String> comptes,
    List<int> vus,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall!;
    final lw = LwColors.of(context);
    int n(Map<String, dynamic>? l, String k) => l?[k] is int ? l![k] as int : 0;
    BarChartRodData barre(Map<String, dynamic>? l) {
      final v = n(l, 'wins'), nu = n(l, 'draws'), d = n(l, 'losses');
      final t = v + nu + d;
      if (t == 0) return BarChartRodData(toY: 0, width: 14);
      final a = 100.0 * v / t, b = 100.0 * (v + nu) / t;
      return BarChartRodData(
        toY: 100,
        width: 14,
        color: const Color(0x00000000),
        borderRadius: BorderRadius.zero,
        rodStackItems: [
          BarChartRodStackItem(0, a, lw.win),
          BarChartRodStackItem(a, b, lw.draw),
          BarChartRodStackItem(b, 100, lw.loss),
        ],
      );
    }

    return _carte(
      'Victoires, nuls et défaites par manche · ${modesTournoi[_mode]}',
      'Part des combats du classement final${vus.length > 1 ? ' ; une barre par compte, dans l\'ordre ${vus.map((f) => comptes[f]).join(', ')}' : ' de ${comptes[vus.first]}'}. '
          'Touche une barre pour le nombre de combats.',
      [
        SizedBox(
          height: 200,
          child: BarChart(
            BarChartData(
              minY: 0,
              maxY: 100,
              gridData: const FlGridData(drawVerticalLine: false),
              borderData: FlBorderData(show: false),
              barGroups: [
                for (final (i, m) in manches.indexed)
                  BarChartGroupData(
                    x: i,
                    barsSpace: 4,
                    barRods: [for (final f in vus) barre(m.finale(f))],
                  ),
              ],
              titlesData: _axes(
                gauche: (v) => '${v.round()} %',
                pasGauche: 25,
                bas: (i) => i >= 0 && i < manches.length
                    ? jourCourt(manches[i].semaine)
                    : null,
              ),
              barTouchData: BarTouchData(
                touchTooltipData: BarTouchTooltipData(
                  getTooltipColor: (_) => scheme.surfaceContainerHigh,
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                  getTooltipItem: (group, _, _, rod) {
                    final m = manches[group.x];
                    final f = vus[rod];
                    final l = m.finale(f);
                    if (l == null) return null;
                    return BarTooltipItem(
                      '${comptes[f]} · manche ${m.numero} du ${jourCourt(m.semaine)}\n'
                      '${n(l, 'wins')} V · ${n(l, 'draws')} N · ${n(l, 'losses')} D'
                      ' · ${rangTexte(l['position'], l['participants'])}',
                      small.copyWith(color: scheme.onSurface),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 16,
          children: [
            for (final (c, nom) in [
              (lw.win, 'Victoires'),
              (lw.draw, 'Nuls'),
              (lw.loss, 'Défaites'),
            ])
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 10, height: 10, color: c),
                  const SizedBox(width: 6),
                  Text(nom),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

/// Classement général de chaque semaine (tous modes), en tableau : il n'y a qu'une ligne par semaine.
class _General extends StatelessWidget {
  const _General({
    required this.comptes,
    required this.vus,
    required this.essai,
  });
  final Map<int, String> comptes;
  final List<int> vus;
  final int essai;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      key: ValueKey('general-$essai'),
      stream: mine('aiTournamentGeneral').snapshots(),
      builder: (context, snap) {
        if (!snap.hasData) return const SizedBox.shrink();
        final lignes =
            [
              for (final d in snap.data!.docs)
                if (vus.contains(d.data()['farmerId'])) d.data(),
            ]..sort((a, b) {
              final s = '${b['week']}'.compareTo('${a['week']}');
              return s != 0
                  ? s
                  : '${comptes[a['farmerId']]}'.compareTo(
                      '${comptes[b['farmerId']]}',
                    );
            });
        if (lignes.isEmpty) return const SizedBox.shrink();
        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Classement général par semaine · tous les modes',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                Text(
                  'Total des points des six manches, puis la place de chaque manche. Leek Wars ne publie le rang général '
                  'que pour les 20 premiers.',
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 8),
                for (final g in lignes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      '${jourCourt('${g['week']}')}${g['finished'] == true ? '' : ' (en cours)'} · ${comptes[g['farmerId']] ?? g['farmerName']} : '
                      '${g['position'] is int ? '${rangTexte(g['position'], g['participants'])} · ' : ''}'
                      '${g['total'] is num ? '${(g['total'] as num).round()} points' : ''}\n'
                      '${_places(g['places'])}',
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _places(Object? places) {
    if (places is! Map) return '';
    final cles = places.keys.map((k) => '$k').toList()..sort();
    return [for (final k in cles) 'M$k ${rangTexte(places[k], null)}']
        .join(' · ');
  }
}
