import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/etats.dart';
import 'tournoi_ia_calcul.dart';

/// Section « Évolution sur plusieurs semaines » de la vue Tournoi d'IA : le score de chaque manche d'un mode, semaine
/// après semaine, un trait par compte. Tout vient des manches déjà lues par la vue semaine.
class TournoiIaEvolution extends StatefulWidget {
  const TournoiIaEvolution({
    super.key,
    required this.manches,
    required this.comptes,
    required this.ordre,
  });

  final List<MancheIa> manches;
  final Map<int, String> comptes;
  final List<int> ordre;

  @override
  State<TournoiIaEvolution> createState() => _TournoiIaEvolutionState();
}

class _TournoiIaEvolutionState extends State<TournoiIaEvolution> {
  int _mode = 1;

  /// Couleur et forme du point d'un compte : jamais la couleur seule.
  Color _couleur(int fermier) {
    final scheme = Theme.of(context).colorScheme;
    final c = [scheme.primary, scheme.tertiary, scheme.secondary];
    return c[widget.ordre.indexOf(fermier) % c.length];
  }

  bool _rond(int fermier) => widget.ordre.indexOf(fermier).isEven;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall!;
    final manches = widget.manches.where((m) => m.mode == _mode).toList();
    final series = [
      for (final f in widget.ordre)
        (
          f,
          [
            for (final (i, m) in manches.indexed)
              if (m.score(f) != null)
                FlSpot(i.toDouble(), m.score(f)!.score * 100),
          ],
        ),
    ].where((s) => s.$2.isNotEmpty).toList();
    final semaines = {
      for (final m in manches)
        if (widget.ordre.any((f) => m.score(f) != null)) m.semaine,
    }.length;
    final mention = mentionMode(_mode);
    final pas = manches.length <= 8 ? 1.0 : (manches.length / 8).ceilToDouble();
    return Column(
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
        const SizedBox(height: 8),
        Text(
          'Score de chaque manche ${modesTournoi[_mode]}, en %. Touche un point pour le rang et les combats.'
          '${mention != null ? ' $mention' : ''}',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        if (series.isEmpty)
          EtatVide('Aucune manche ${modesTournoi[_mode]} relevée.')
        else ...[
          SizedBox(
            height: 220,
            child: LineChart(
              LineChartData(
                minX: -0.3,
                maxX: manches.length - 0.7,
                minY: 0,
                maxY: 100,
                gridData: const FlGridData(drawVerticalLine: false),
                borderData: FlBorderData(show: false),
                lineBarsData: [
                  for (final (f, spots) in series)
                    LineChartBarData(
                      spots: spots,
                      color: _couleur(f),
                      barWidth: 2,
                      dotData: FlDotData(
                        getDotPainter: (_, _, _, _) => _rond(f)
                            ? FlDotCirclePainter(
                                radius: 4,
                                color: _couleur(f),
                                strokeWidth: 0,
                              )
                            : FlDotSquarePainter(
                                size: 8,
                                color: _couleur(f),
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
                      reservedSize: 46,
                      interval: 25,
                      getTitlesWidget: (v, meta) => SideTitleWidget(
                        meta: meta,
                        child: Text('${v.round()} %', style: small),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 24,
                      interval: pas,
                      getTitlesWidget: (v, meta) {
                        final i = v.round();
                        final ok =
                            v == v.roundToDouble() &&
                            i >= 0 &&
                            i < manches.length;
                        return SideTitleWidget(
                          meta: meta,
                          child: Text(
                            ok ? manches[i].etiquette() : '',
                            style: small,
                          ),
                        );
                      },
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
                          final f = series[s.barIndex].$1;
                          final m = manches[s.x.round()];
                          final sc = m.score(f)!;
                          return LineTooltipItem(
                            '${widget.comptes[f]} · ${m.etiquette()}\n'
                            '${rangManche(m.lignes[f]!)}\n'
                            'score ${pourCent(sc.score)} · ${sc.combats} combats',
                            small.copyWith(color: _couleur(f)),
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
            children: [
              for (final (f, _) in series)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: _couleur(f),
                        shape: _rond(f) ? BoxShape.circle : BoxShape.rectangle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(widget.comptes[f]!),
                  ],
                ),
            ],
          ),
          if (semaines < 3) ...[
            const SizedBox(height: 8),
            Text(
              'Il faut 3 semaines classées pour voir une tendance.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ],
    );
  }
}
