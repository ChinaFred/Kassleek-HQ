import 'dart:math';

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/theme.dart';
import '../../core/versions.dart';
import '../combats/indicateurs.dart';
import 'stats.dart';
import 'stats_jours.dart';
import 'stats_questions.dart';

/// Couleur fixe d'un poireau sur tous les graphiques : rang de son nom dans la liste alphabétique de nos poireaux.
/// Pas de vert ni de rouge, réservés aux victoires et défaites ; teintes plus claires en thème sombre.
Color couleurPoireau(BuildContext context, List<String> tous, String leek) {
  const clair = [
    Color(0xFF1E6FD9),
    Color(0xFFE07B00),
    Color(0xFF8E24AA),
    Color(0xFF00838F),
    Color(0xFFC2185B),
    Color(0xFF6D4C41),
    Color(0xFF3949AB),
    Color(0xFF827717),
  ];
  const sombre = [
    Color(0xFF64A8FF),
    Color(0xFFFFA940),
    Color(0xFFCE7BE0),
    Color(0xFF4DD0E1),
    Color(0xFFF06292),
    Color(0xFFBCAAA4),
    Color(0xFF9FA8DA),
    Color(0xFFDCE775),
  ];
  final p = Theme.of(context).brightness == Brightness.dark ? sombre : clair;
  final i = tous.indexOf(leek);
  return p[(i < 0 ? 0 : i) % p.length];
}

String _pts(double v) =>
    '${v >= 0 ? '+' : ''}${nombre((v * 10).round() / 10)} pts';
String _pct(double v) => '${(v * 100).round()} %';

/// Fournit aux cartes l'action de l'icône d'aide de leur titre : pré-remplir une question à Claude sur la carte.
/// Sans elle (aucun ancêtre), l'icône n'apparaît pas.
class QuestionSurCarte extends InheritedWidget {
  const QuestionSurCarte({
    super.key,
    required this.poser,
    required super.child,
  });
  final void Function(String titre) poser;

  static QuestionSurCarte? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<QuestionSurCarte>();

  @override
  bool updateShouldNotify(QuestionSurCarte oldWidget) =>
      oldWidget.poser != poser;
}

/// Carte du tableau de bord : titre en question, icône « Poser une question sur cette carte », bandeau « Indice » sous 20 combats, graphique ou état vide, phrase
/// de lecture, échantillon et « Voir les chiffres » repliable.
class CarteStat extends StatelessWidget {
  const CarteStat({
    super.key,
    required this.titre,
    required this.n,
    required this.lecture,
    this.graphique,
    this.vide,
    this.chiffres = const [],
    this.unite = 'combats',
  });

  final String titre, lecture, unite;
  final int n;
  final Widget? graphique;

  /// Message de l'état vide : remplace le graphique et les chiffres.
  final String? vide;

  /// Tableau de « Voir les chiffres » : la première ligne est l'en-tête.
  final List<List<String>> chiffres;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final empty = vide != null || graphique == null;
    final question = QuestionSurCarte.maybeOf(context);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(titre, style: theme.textTheme.titleMedium),
                ),
                if (question != null)
                  IconButton(
                    tooltip: 'Poser une question sur cette carte',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.help_outline, size: 20),
                    onPressed: () => question.poser(titre),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (!empty && n < seuilIndice) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: lw.gold.withValues(alpha: 0.12),
                  border: Border.all(color: lw.gold.withValues(alpha: 0.5)),
                ),
                child: Text(
                  'Indice : $n $unite, trop peu pour conclure.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (empty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    vide ?? 'Aucune donnée.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
              )
            else
              graphique!,
            const SizedBox(height: 8),
            Text(lecture, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 2),
            Text(
              'n = $n $unite',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (!empty && chiffres.length > 1)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: Text(
                  'Voir les chiffres',
                  style: theme.textTheme.bodyMedium,
                ),
                children: [_Tableau(chiffres)],
              ),
          ],
        ),
      ),
    );
  }
}

class _Tableau extends StatelessWidget {
  const _Tableau(this.rows);
  final List<List<String>> rows;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        children: [
          for (final (r, row) in rows.indexed)
            TableRow(
              decoration: r.isOdd
                  ? BoxDecoration(color: LwColors.of(context).row)
                  : null,
              children: [
                for (final (i, c) in row.indexed)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    child: Text(
                      c,
                      textAlign: i == 0 ? TextAlign.start : TextAlign.end,
                      style: r == 0
                          ? small?.copyWith(fontWeight: FontWeight.bold)
                          : small,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Légende : carré de couleur et libellé, sous le graphique.
class Legende extends StatelessWidget {
  const Legende(this.items, {super.key});
  final List<(Color, String)> items;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Wrap(
      spacing: 12,
      runSpacing: 4,
      children: [
        for (final (c, t) in items)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 12, height: 12, color: c),
              const SizedBox(width: 4),
              Flexible(
                child: Text(t, style: Theme.of(context).textTheme.bodySmall),
              ),
            ],
          ),
      ],
    ),
  );
}

/// Graphique temporel commun aux cartes 1 et 2 : une courbe par série, axe des dates en bas.
Widget _courbes(
  BuildContext context, {
  required List<(Serie, Color)> series,
  double height = 220,
  List<(String, double)> versions = const [],
  bool zero = false,
  String Function(double)? valeur,
}) => _Courbes(
  series: series,
  height: height,
  versions: versions,
  zero: zero,
  valeur: valeur,
);

/// Courbes dans le temps, zoomables sur l'axe du temps (pincement, molette, glisser), comme la courbe du talent de
/// l'écran Versions. Les dates de l'axe suivent la période affichée ; « Toute la période » annule le zoom.
class _Courbes extends StatefulWidget {
  const _Courbes({
    required this.series,
    required this.height,
    required this.versions,
    required this.zero,
    required this.valeur,
  });
  final List<(Serie, Color)> series;
  final double height;
  final List<(String, double)> versions;
  final bool zero;
  final String Function(double)? valeur;

  @override
  State<_Courbes> createState() => _CourbesState();
}

class _CourbesState extends State<_Courbes> {
  final _zoom = TransformationController();

  /// Largeur de la zone tracée (sans l'axe des valeurs), pour convertir le zoom en période.
  double _largeur = 1;

  static const _axe = 44.0;

  @override
  void initState() {
    super.initState();
    _zoom.addListener(_rafraichir);
  }

  void _rafraichir() => setState(() {});

  @override
  void dispose() {
    _zoom
      ..removeListener(_rafraichir)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall!;
    final series = widget.series;
    final all = [for (final (s, _) in series) ...s.points];
    var minX = all.map((p) => p.x).reduce(min);
    var maxX = all.map((p) => p.x).reduce(max);
    if (maxX - minX < 1) {
      minX -= 0.5;
      maxX += 0.5;
    }
    final fmt = widget.valeur ?? (v) => nombre(v.round());
    // Période visible, déduite du zoom (échelle et décalage horizontal).
    final m = _zoom.value;
    final echelle = m.getMaxScaleOnAxis();
    final zoome = echelle > 1.01;
    final span = (maxX - minX) / echelle;
    final debut =
        (minX + (-m.getTranslation().x / (echelle * _largeur)) * (maxX - minX))
            .clamp(minX, maxX - span);
    final heure = span < 3;
    String date(double x) {
      final d = DateTime.fromMillisecondsSinceEpoch((x * 86400000).round());
      return heure ? '${d.day}/${d.month} ${d.hour}h' : '${d.day}/${d.month}';
    }

    final shown = widget.versions
        .where((v) => v.$2 >= debut && v.$2 <= debut + span)
        .toList();
    final labels = shown.length <= 8;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                zoome ? 'Du ${date(debut)} au ${date(debut + span)}.' : 'Pince ou fais tourner la molette pour zoomer sur une période.',
                style: small.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            if (zoome)
              IconButton(
                tooltip: 'Toute la période',
                icon: const Icon(Icons.zoom_out_map),
                onPressed: () => _zoom.value = Matrix4.identity(),
              ),
          ],
        ),
        LayoutBuilder(
          builder: (context, box) {
            _largeur = max(1, box.maxWidth - _axe);
            return SizedBox(
              height: widget.height,
              child: LineChart(
                transformationConfig: FlTransformationConfig(
                  scaleAxis: FlScaleAxis.horizontal,
                  // Une heure au plus serré.
                  maxScale: max(1, min(500, (maxX - minX) * 24)),
                  trackpadScrollCausesScale: true,
                  transformationController: _zoom,
                ),
                LineChartData(
                  minX: minX,
                  maxX: maxX,
                  clipData: const FlClipData.horizontal(),
                  lineBarsData: [
                    for (final (s, c) in series)
                      LineChartBarData(
                        spots: [for (final p in s.points) FlSpot(p.x, p.y)],
                        color: c,
                        barWidth: 2,
                        dotData: FlDotData(show: s.points.length == 1),
                      ),
                  ],
                  gridData: const FlGridData(drawVerticalLine: false),
                  borderData: FlBorderData(show: false),
                  extraLinesData: ExtraLinesData(
                    horizontalLines: [
                      if (widget.zero)
                        HorizontalLine(
                          y: 0,
                          color: scheme.outline,
                          strokeWidth: 1,
                        ),
                    ],
                    verticalLines: [
                      for (final (n, x) in widget.versions)
                        VerticalLine(
                          x: x,
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                          strokeWidth: 1,
                          dashArray: [4, 4],
                          label: VerticalLineLabel(
                            show: labels,
                            alignment: Alignment.topRight,
                            padding: const EdgeInsets.only(left: 2, top: 2),
                            style: small.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                            labelResolver: (_) => n,
                          ),
                        ),
                    ],
                  ),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(),
                    rightTitles: const AxisTitles(),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: _axe,
                        getTitlesWidget: (v, meta) => SideTitleWidget(
                          meta: meta,
                          child: Text(fmt(v), style: small),
                        ),
                      ),
                    ),
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 24,
                        // Quatre dates sur la période visible.
                        interval: max(1 / 24, span / 4),
                        getTitlesWidget: (v, meta) => SideTitleWidget(
                          meta: meta,
                          child: Text(date(v), style: small),
                        ),
                      ),
                    ),
                  ),
                  lineTouchData: LineTouchData(
                    touchTooltipData: LineTouchTooltipData(
                      getTooltipColor: (_) => scheme.surfaceContainerHigh,
                      getTooltipItems: (spots) => [
                        for (final s in spots)
                          LineTooltipItem(
                            '${series[s.barIndex].$1.leek} · ${date(s.x)} : ${fmt(s.y)}',
                            small.copyWith(color: series[s.barIndex].$2),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Carte 1 : « Mon IA progresse-t-elle ? »
class CarteProgression extends StatelessWidget {
  const CarteProgression({
    super.key,
    required this.groupes,
    required this.leek,
    required this.tous,
    this.parmi,
  });
  final List<GroupeStats> groupes;
  final String? leek;
  final List<String> tous;

  /// Poireaux de la sélection (compte ou tous les nôtres) ; null : tous les poireaux de `us`.
  final Set<String>? parmi;

  @override
  Widget build(BuildContext context) {
    final leeks = leek == null
        ? poireauxParCombats(groupes, parmi: parmi).take(4).toList()
        : [leek!];
    final series = [for (final l in leeks) ecartGlissant(groupes, l)]
        .where((s) => s.points.isNotEmpty)
        .toList();
    final n = series.fold(0, (a, s) => a + s.n);
    final versions = debutsVersions(groupes);
    return CarteStat(
      titre: 'Mon IA progresse-t-elle ?',
      n: n,
      lecture: 'Au-dessus de 0, ton poireau gagne plus que son talent ne le prédit. Une baisse après une version : revois-la.',
      vide: series.isEmpty
          ? 'Aucun combat avec le talent des deux camps.'
          : null,
      graphique: series.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _courbes(
                  context,
                  series: [
                    for (final s in series)
                      (s, couleurPoireau(context, tous, s.leek)),
                  ],
                  versions: versions,
                  zero: true,
                  valeur: (v) => '${v >= 0 ? '+' : ''}${v.round()}',
                ),
                Legende([
                  for (final s in series)
                    (
                      couleurPoireau(context, tous, s.leek),
                      '${s.leek} (${s.n})',
                    ),
                ]),
                Text(
                  'Écart en points de % : moyenne glissante sur $seuilIndice combats. Pointillés : première partie '
                  'de chaque version.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
      chiffres: [
        ['Poireau', 'Combats', 'Écart au début', 'Écart à la fin'],
        for (final s in series)
          [s.leek, '${s.n}', _pts(s.points.first.y), _pts(s.points.last.y)],
      ],
    );
  }
}

/// Carte 2 : « Mon poireau monte-t-il ? »
class CarteMontee extends StatelessWidget {
  const CarteMontee({
    super.key,
    required this.groupes,
    required this.leek,
    required this.tous,
    this.parmi,
  });
  final List<GroupeStats> groupes;
  final String? leek;
  final List<String> tous;

  /// Poireaux de la sélection (compte ou tous les nôtres) ; null : tous les poireaux de `us`.
  final Set<String>? parmi;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    final leeks = leek == null
        ? poireauxParCombats(groupes, parmi: parmi).take(8).toList()
        : [leek!];
    final talents = [for (final l in leeks) evolution(groupes, l, 'talent')]
        .where((s) => s.points.isNotEmpty)
        .toList();
    final niveau = leek == null ? null : evolution(groupes, leek!, 'level');
    final n = talents.fold(0, (a, s) => a + s.n);
    Color c(String l) => couleurPoireau(context, tous, l);
    return CarteStat(
      titre: 'Mon poireau monte-t-il ?',
      n: n,
      lecture: 'Le talent suit tes résultats, le niveau suit l\'expérience.',
      vide: talents.isEmpty ? 'Aucun talent connu dans ces combats.' : null,
      graphique: talents.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Talent', style: small),
                _courbes(
                  context,
                  series: [for (final s in talents) (s, c(s.leek))],
                  height: leek == null ? 220 : 160,
                ),
                if (niveau != null && niveau.points.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('Niveau', style: small),
                  _courbes(
                    context,
                    series: [(niveau, c(niveau.leek).withValues(alpha: 0.7))],
                    height: 120,
                  ),
                ],
                if (leek == null)
                  Legende([for (final s in talents) (c(s.leek), s.leek)]),
              ],
            ),
      chiffres: [
        [
          'Poireau',
          'Talent au début',
          'Talent à la fin',
          if (niveau != null) 'Niveau',
        ],
        for (final s in talents)
          [
            s.leek,
            nombre(s.points.first.y),
            nombre(s.points.last.y),
            if (niveau != null)
              niveau.points.isEmpty
                  ? '?'
                  : '${nombre(niveau.points.first.y)} → ${nombre(niveau.points.last.y)}',
          ],
      ],
    );
  }
}

/// Barre horizontale en parts (flex), sans texte.
class BarreParts extends StatelessWidget {
  const BarreParts(this.parts, {super.key, this.height = 14});
  final List<(int, Color)> parts;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Row(
      children: [
        for (final (v, c) in parts)
          if (v > 0)
            Expanded(
              flex: v,
              child: Container(color: c),
            ),
      ],
    ),
  );
}

/// Écart au talent et son intervalle, sur une échelle centrée sur 0 (± `echelle`).
class _EcartIc extends StatelessWidget {
  const _EcartIc(this.delta, this.ic, this.echelle);
  final double delta;
  final double? ic;
  final double echelle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    return SizedBox(
      height: 14,
      child: CustomPaint(
        size: Size.infinite,
        painter: _EcartPainter(
          delta: delta,
          ic: ic,
          echelle: echelle,
          axe: scheme.outline,
          couleur: delta >= 0 ? lw.winText : lw.lossText,
        ),
      ),
    );
  }
}

class _EcartPainter extends CustomPainter {
  _EcartPainter({
    required this.delta,
    required this.ic,
    required this.echelle,
    required this.axe,
    required this.couleur,
  });
  final double delta, echelle;
  final double? ic;
  final Color axe, couleur;

  @override
  void paint(Canvas canvas, Size size) {
    double x(double v) =>
        size.width / 2 +
        (v.clamp(-echelle, echelle) / echelle) * size.width / 2;
    final mid = size.height / 2;
    final p = Paint()
      ..color = axe
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, mid), Offset(size.width, mid), p);
    canvas.drawLine(Offset(x(0), 0), Offset(x(0), size.height), p);
    final c = Paint()
      ..color = couleur
      ..strokeWidth = 2;
    if (ic != null) {
      canvas.drawLine(
        Offset(x(delta - ic!), mid),
        Offset(x(delta + ic!), mid),
        c,
      );
      for (final e in [delta - ic!, delta + ic!]) {
        canvas.drawLine(Offset(x(e), mid - 4), Offset(x(e), mid + 4), c);
      }
    }
    canvas.drawCircle(Offset(x(delta), mid), 4, c);
  }

  @override
  bool shouldRepaint(_EcartPainter old) =>
      old.delta != delta ||
      old.ic != ic ||
      old.echelle != echelle ||
      old.couleur != couleur;
}

/// Carte 3 : « Quelle version joue le mieux ? »
class CarteVersions extends StatelessWidget {
  const CarteVersions({super.key, required this.groupes});
  final List<GroupeStats> groupes;

  @override
  Widget build(BuildContext context) {
    final lw = LwColors.of(context);
    final theme = Theme.of(context);
    final list = bilanVersions(groupes);
    final n = list.fold(0, (a, v) => a + v.agg.n);
    final echelle = max(
      0.1,
      list
          .map((v) => (v.agg.delta ?? 0).abs() + (v.agg.ic95 ?? 0))
          .fold(0.0, max),
    );
    return CarteStat(
      titre: 'Quelle version joue le mieux ?',
      n: n,
      lecture: 'Compare les écarts, pas les % de victoire : les adversaires changent.',
      vide: list.isEmpty ? 'Aucun combat d\'une version connue.' : null,
      graphique: list.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final v in list)
                  Tooltip(
                    message: versionIa(v.aiVersion),
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '${v.libelle} · ${v.agg.n} combats',
                                style: theme.textTheme.bodyMedium,
                              ),
                              if (v.agg.indice) const Pastille('indice'),
                              if (v.agg.delta != null)
                                Text(
                                  '${_pts(v.agg.delta! * 100)}${v.agg.ic95 == null ? '' : ' ± ${nombre((v.agg.ic95! * 1000).round() / 10)}'}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: v.agg.delta! >= 0
                                        ? lw.winText
                                        : lw.lossText,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: BarreParts([
                                  (v.agg.wins, lw.win),
                                  (v.agg.draws, lw.draw),
                                  (v.agg.losses, lw.loss),
                                ]),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: v.agg.delta == null
                                    ? const SizedBox.shrink()
                                    : _EcartIc(
                                        v.agg.delta!,
                                        v.agg.ic95,
                                        echelle,
                                      ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                Legende([
                  (lw.win, 'Victoires'),
                  (lw.draw, 'Nuls'),
                  (lw.loss, 'Défaites'),
                ]),
                const SizedBox(height: 4),
                Text(
                  'À droite : écart au talent, en points, centré sur 0. Trait : intervalle à 95 % '
                  '(erreur standard × 1,96).',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
      chiffres: [
        ['Version', 'Combats', 'V / N / D', '% V', 'Écart', '± 95 %'],
        for (final v in list)
          [
            v.libelle,
            '${v.agg.n}',
            '${v.agg.wins} / ${v.agg.draws} / ${v.agg.losses}',
            _pct(v.agg.winRate),
            v.agg.delta == null ? '?' : _pts(v.agg.delta! * 100),
            v.agg.ic95 == null
                ? '?'
                : nombre((v.agg.ic95! * 1000).round() / 10),
          ],
      ],
    );
  }
}

/// Carte 4 : « Est-ce que je bats les plus forts ? »
class CarteForts extends StatelessWidget {
  const CarteForts({super.key, required this.groupes});
  final List<GroupeStats> groupes;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall!;
    final tranches = tranchesTalent(groupes);
    final n = tranches.fold(0, (a, t) => a + t.n);
    return CarteStat(
      titre: 'Est-ce que je bats les plus forts ?',
      n: n,
      lecture: 'Une barre au-dessus du repère : tu fais mieux que prévu contre ces adversaires.',
      vide: n == 0 ? 'Aucun combat avec le talent des deux camps.' : null,
      graphique: n == 0
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 220,
                  child: BarChart(
                    BarChartData(
                      minY: 0,
                      maxY: 100,
                      gridData: const FlGridData(drawVerticalLine: false),
                      borderData: FlBorderData(show: false),
                      barGroups: [
                        for (final (i, t) in tranches.indexed)
                          BarChartGroupData(
                            x: i,
                            barRods: [
                              if (t.n == 0)
                                BarChartRodData(toY: 0, width: 18)
                              else
                                () {
                                  final reel = t.score! * 100,
                                      att = t.expected! * 100;
                                  return BarChartRodData(
                                    toY: min(100, max(reel, att + 1.5)),
                                    width: 18,
                                    color: const Color(0x00000000),
                                    borderRadius: BorderRadius.zero,
                                    rodStackItems: [
                                      BarChartRodStackItem(
                                        0,
                                        reel,
                                        t.indice
                                            ? scheme.primary.withValues(
                                                alpha: 0.45,
                                              )
                                            : scheme.primary,
                                      ),
                                      BarChartRodStackItem(
                                        max(0, att - 1.5),
                                        min(100, att + 1.5),
                                        scheme.onSurface,
                                      ),
                                    ],
                                  );
                                }(),
                            ],
                          ),
                      ],
                      titlesData: FlTitlesData(
                        topTitles: const AxisTitles(),
                        rightTitles: const AxisTitles(),
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 40,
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
                            reservedSize: 34,
                            getTitlesWidget: (v, meta) => SideTitleWidget(
                              meta: meta,
                              child: Text(
                                tranchesLibelles[v.toInt()].replaceAll(
                                  ' à ',
                                  '\n',
                                ),
                                textAlign: TextAlign.center,
                                style: small.copyWith(fontSize: 10),
                              ),
                            ),
                          ),
                        ),
                      ),
                      barTouchData: BarTouchData(
                        touchTooltipData: BarTouchTooltipData(
                          getTooltipColor: (_) => scheme.surfaceContainerHigh,
                          getTooltipItem: (group, _, _, _) {
                            final t = tranches[group.x];
                            if (t.n == 0) return null;
                            return BarTooltipItem(
                              'Adversaire ${tranchesAdversaire[group.x]}\nRéel ${_pct(t.score!)} · attendu ${_pct(t.expected!)}\n${t.n} combats',
                              small.copyWith(color: scheme.onSurface),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                // Sens de l'axe en clair : à gauche, des adversaires plus forts que toi.
                Padding(
                  padding: const EdgeInsets.only(left: 40),
                  child: Row(
                    children: [
                      Icon(Icons.arrow_back, size: 14, color: small.color),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text('Adversaire plus fort', style: small),
                      ),
                      Expanded(
                        child: Text(
                          'Adversaire plus faible',
                          style: small,
                          textAlign: TextAlign.end,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(Icons.arrow_forward, size: 14, color: small.color),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Ton talent moins celui de l\'adversaire : -200, il a 200 de talent de plus que toi.',
                  style: small,
                  textAlign: TextAlign.center,
                ),
                Legende([
                  (scheme.primary, '% de victoire réel (nul = ½)'),
                  (scheme.onSurface, '% attendu selon le talent'),
                  (
                    scheme.primary.withValues(alpha: 0.45),
                    'moins de $seuilIndice combats',
                  ),
                ]),
              ],
            ),
      chiffres: [
        ['Écart de talent', 'Adversaire', 'Combats', 'Réel', 'Attendu'],
        for (final (i, t) in tranches.indexed)
          if (t.n > 0)
            [
              tranchesLibelles[i],
              tranchesAdversaire[i],
              '${t.n}',
              _pct(t.score!),
              _pct(t.expected!),
            ],
      ],
    );
  }
}

/// Carte 5 : « Comment je perds ? »
class CarteDefaites extends StatelessWidget {
  const CarteDefaites({super.key, required this.groupes});
  final List<GroupeStats> groupes;

  @override
  Widget build(BuildContext context) {
    final lw = LwColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final d = partsDefaites(groupes);
    final n = d.classees;
    String part(int v) => n == 0 ? '0 %' : '${(100 * v / n).round()} %';
    final parts = [
      (d.mortTot, lw.loss, 'Mort au tour 5 ou avant'),
      (d.mortTard, lw.stat('tp', scheme), 'Mort plus tard'),
      (
        d.limiteLoin,
        lw.draw,
        'Limite de tours, adversaire à 50 % de vie ou plus',
      ),
      (
        d.limitePresque,
        lw.gold,
        'Limite de tours, adversaire sous 50 % : presque gagné',
      ),
    ];
    return CarteStat(
      titre: 'Comment je perds ?',
      n: n,
      unite: 'défaites',
      lecture: 'La plus grande part dit quoi corriger en premier.',
      vide: d.total == 0
          ? 'Aucune défaite sur cette période.'
          : n == 0
          ? 'Aucune défaite avec ses indicateurs.'
          : null,
      graphique: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BarreParts([for (final (v, c, _) in parts) (v, c)], height: 22),
          Legende([for (final (v, c, t) in parts) (c, '$t : ${part(v)} ($v)')]),
          if (d.sansIndicateurs > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${d.sansIndicateurs} défaite${d.sansIndicateurs > 1 ? 's' : ''} sans indicateurs, non comptée${d.sansIndicateurs > 1 ? 's' : ''}.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
      chiffres: [
        ['Cause', 'Défaites', 'Part'],
        for (final (v, _, t) in parts) [t, '$v', part(v)],
        if (d.sansIndicateurs > 0)
          ['Sans indicateurs', '${d.sansIndicateurs}', ''],
      ],
    );
  }
}

/// Barre de progression carrée (0 à 1) dans une couleur.
class _Jauge extends StatelessWidget {
  const _Jauge(this.value, this.color);
  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    height: 12,
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    alignment: Alignment.centerLeft,
    child: FractionallySizedBox(
      widthFactor: value.clamp(0, 1).toDouble(),
      child: Container(color: color),
    ),
  );
}

/// Carte 6 : « Mon IA gaspille-t-elle ses tours ? »
class CarteGaspillage extends StatelessWidget {
  const CarteGaspillage({super.key, required this.groupes, required this.leek});
  final List<GroupeStats> groupes;
  final String? leek;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final list = gaspillageParVersion(
      groupes,
      leek: leek,
    ).where((g) => g.partSous != null || g.analyses > 0).toList();
    final n = list.fold(0, (a, g) => a + g.combats);
    final analyses = list.fold(0, (a, g) => a + g.analyses);
    return CarteStat(
      titre: 'Mon IA gaspille-t-elle ses tours ?',
      n: n,
      lecture:
          'Recherche écourtée : l\'IA arrête sa recherche pour tenir son budget '
          'et joue le meilleur plan trouvé (normal). Coupure du jeu : le jeu a '
          'coupé l\'IA, le tour est perdu.',
      vide: list.isEmpty
          ? 'Aucun combat d\'une version connue avec ses indicateurs.'
          : null,
      graphique: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final g in list)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${g.libelle} · ${g.partSous == null ? 'PT inconnus' : '${_pct(g.partSous!)} des tours sous les PT max'}',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 4),
                  _Jauge(g.partSous ?? 0, lw.stat('tp', theme.colorScheme)),
                  const SizedBox(height: 2),
                  if (g.analyses == 0)
                    Text(
                      'Coupures : aucun journal analysé (sur ${g.combats} combats).',
                      style: theme.textTheme.bodySmall,
                    )
                  else ...[
                    Text(
                      'Sur ${g.analyses} combat${g.analyses > 1 ? 's' : ''} analysé${g.analyses > 1 ? 's' : ''} (sur ${g.combats}) :',
                      style: theme.textTheme.bodySmall,
                    ),
                    Text(
                      '${g.jeu} coupure${g.jeu > 1 ? 's' : ''} du jeu',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: g.jeu > 0 ? lw.lossText : null,
                        fontWeight: g.jeu > 0 ? FontWeight.bold : null,
                      ),
                    ),
                    Text(
                      '${g.ecourtees} recherche${g.ecourtees > 1 ? 's' : ''} écourtée${g.ecourtees > 1 ? 's' : ''}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (g.nonDistinguees > 0)
                      Text(
                        '${g.nonDistinguees} coupure${g.nonDistinguees > 1 ? 's' : ''} non distinguée${g.nonDistinguees > 1 ? 's' : ''} (journaux analysés avant la distinction)',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ],
              ),
            ),
          Text(
            'Coupures comptées sur les $analyses combats dont le journal a été analysé (« Analyser ce combat »).',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
      chiffres: [
        [
          'Version',
          'Combats',
          'Tours sous PT max',
          'Journaux analysés',
          'Coupures du jeu',
          'Recherches écourtées',
          'Non distinguées',
        ],
        for (final g in list)
          [
            g.libelle,
            '${g.combats}',
            g.partSous == null ? '?' : _pct(g.partSous!),
            '${g.analyses}',
            '${g.jeu}',
            '${g.ecourtees}',
            '${g.nonDistinguees}',
          ],
      ],
    );
  }
}

/// Carte 7 : « Mon équipement sert-il ? » : usages par tour, part du maximum possible, dégâts par PT.
class CarteEquipement extends StatelessWidget {
  const CarteEquipement({
    super.key,
    required this.groupes,
    required this.leek,
    required this.catalog,
    required this.stats,
  });
  final List<GroupeStats> groupes;
  final String? leek;
  final Map<String, dynamic> catalog;

  /// Caractéristiques actuelles du poireau (`leeks.stats`), null si inconnues.
  final Map? stats;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    const lecture = 'Un item jamais utilisé occupe une place pour rien.';
    if (leek == null) {
      return const CarteStat(
        titre: 'Mon équipement sert-il ?',
        n: 0,
        lecture: lecture,
        vide:
            'Choisis un poireau en haut pour voir l\'usage de son équipement.',
      );
    }
    final eq = usageEquipement(groupes, leek!);
    String label(String key) => itemLabel(catalog[key] as Map?, key);
    final lignes = [
      for (final it in eq.items)
        () {
          final item = catalog[it.key] as Map?;
          final max = maxParTour(item, stats?['tp']);
          return (
            it: it,
            item: item,
            max: max,
            pct: pctDuMax(it.parTour, max),
            dpt: degatsParPT(item, stats),
          );
        }(),
    ];
    String tiret(Object? v) => v == null ? '—' : nombre(v);
    return CarteStat(
      titre: 'Mon équipement sert-il ?',
      n: eq.combats,
      lecture: lecture,
      vide: eq.items.isEmpty
          ? 'Aucun combat de $leek avec ses indicateurs.'
          : null,
      graphique: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final l in lignes)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.it.uses == 0 && l.it.equipe
                        ? '${label(l.it.key)} · Jamais utilisé : à retirer'
                        : '${label(l.it.key)} · ${nombre((l.it.parTour * 100).round() / 100)} par tour',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: l.it.uses == 0 ? lw.lossText : null,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Expanded(
                        child: l.pct == null
                            ? Tooltip(
                                message: raisonSansMax(l.item, stats?['tp']),
                                child: Text(
                                  'Usage : —',
                                  style: theme.textTheme.bodySmall,
                                ),
                              )
                            : Row(
                                children: [
                                  Expanded(
                                    child: _Jauge(
                                      l.pct! / 100,
                                      theme.colorScheme.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    '${l.pct} % du max',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                              ),
                      ),
                      const SizedBox(width: 12),
                      l.dpt == null
                          ? Tooltip(
                              message: raisonSansDegats(l.item, stats),
                              child: Text(
                                'Dégâts / PT : —',
                                style: theme.textTheme.bodySmall,
                              ),
                            )
                          : Text(
                              'Dégâts / PT : ${nombre(l.dpt)}',
                              style: theme.textTheme.bodySmall,
                            ),
                    ],
                  ),
                ],
              ),
            ),
          Text(
            'Usages par tour joué, comptés sur les combats où l\'item était équipé. ${eq.tours} tours en tout. '
            '% du max : part du maximum possible par tour (recharge, usages par tour, PT du poireau). '
            'Dégâts / PT : dégâts directs moyens avec la force actuelle du poireau, critique compris.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
      chiffres: [
        [
          'Item',
          'Usages',
          'Tours',
          'Par tour',
          'Max / tour',
          '% du max',
          'Dégâts / PT',
        ],
        for (final l in lignes)
          [
            label(l.it.key),
            '${l.it.uses}',
            '${l.it.tours}',
            nombre((l.it.parTour * 100).round() / 100),
            l.max == null ? '—' : nombre((l.max! * 100).round() / 100),
            l.pct == null ? '—' : '${l.pct} %',
            tiret(l.dpt),
          ],
      ],
    );
  }
}
