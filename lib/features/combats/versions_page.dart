import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/etats.dart';
import '../../core/icones.dart';
import '../../core/server.dart';
import '../reglages/menu_compte.dart';
import 'analyse_combat_page.dart' show entier;
import 'releve.dart';
import 'revue.dart';

/// En dessous, une version n'a pas assez de combats pour qu'on la juge.
const combatsMinimum = 20;

/// « 9,5 », « +2,5 » : une décimale au plus, virgule française.
String _dec(num v, {bool signe = false}) {
  final s = v == v.roundToDouble()
      ? '${v.round()}'
      : v.toStringAsFixed(1).replaceAll('.', ',');
  return signe && v > 0 ? '+$s' : s;
}

String _date(num s) {
  final d = DateTime.fromMillisecondsSinceEpoch((s * 1000).round());
  return '${d.day}/${d.month}';
}

String nomVersion(Map v) =>
    v['number'] is num ? 'Version ${v['number']}' : 'Version inconnue';

/// Verdict d'une série de combats en une phrase : assez de combats ? plus, autant ou moins de victoires que prévu ?
String verdictSerie(Map t) {
  final n = (t['n'] as num?)?.toInt() ?? 0;
  final gap = (t['gap'] as num?) ?? 0;
  final margin = (t['margin'] as num?) ?? 0;
  if (n == 0) return 'Aucun combat.';
  final base =
      '${_dec(t['observed'] as num)} victoires sur $n combats, on en attendait ${_dec(t['expected'] as num)}';
  if (n < combatsMinimum) {
    return '$base. Pas encore assez de combats pour juger (il en faut $combatsMinimum).';
  }
  if (gap > margin) {
    return '$base : c\'est mieux que prévu, et l\'écart est trop grand pour venir du hasard.';
  }
  if (gap < -margin) {
    return '$base : c\'est moins bien que prévu, et l\'écart est trop grand pour venir du hasard.';
  }
  return '$base : l\'écart (${_dec(gap, signe: true)}) reste dans ce que le hasard peut faire (±${_dec(margin)}).';
}

/// Comparaison avec la version précédente en une phrase.
String? verdictComparaison(Map v, Map? prev) {
  final c = v['vsPrevious'] as Map?;
  if (c == null || prev == null) return null;
  final per10 = c['per10'] as num;
  final margin = c['margin10'] as num;
  final n = ((v['all'] as Map)['n'] as num).toInt();
  final np = ((prev['all'] as Map)['n'] as num).toInt();
  final sens = per10 > 0
      ? '${_dec(per10)} victoire${per10.abs() >= 2 ? 's' : ''} de plus pour 10 combats'
      : per10 < 0
      ? '${_dec(-per10)} victoire${per10.abs() >= 2 ? 's' : ''} de moins pour 10 combats'
      : 'autant de victoires';
  final head =
      'Par rapport à la ${nomVersion(prev).toLowerCase()} : $sens, à talent d\'adversaire égal';
  if (n < combatsMinimum || np < combatsMinimum) {
    return '$head. Trop peu de combats pour conclure.';
  }
  if (per10.abs() > margin) return '$head. La différence est nette.';
  return '$head. La différence reste dans la marge du hasard (±${_dec(margin)}) : on ne peut pas encore conclure.';
}

/// Page « Évolution des versions » d'un poireau depuis la reprise : verdict de la dernière version, courbe du talent avec
/// les périodes de chaque version, revue par Claude de la dernière version (repliée), bilan par version (solo, fermier,
/// équipe).
class VersionsPage extends StatefulWidget {
  const VersionsPage({super.key, this.leekId});
  final int? leekId;

  @override
  State<VersionsPage> createState() => _VersionsPageState();
}

class _VersionsPageState extends State<VersionsPage> {
  int? _leekId;
  List<Map> _leeks = [];
  Map? _history;
  Object? _error;
  bool _loading = true;

  /// Relevé des combats du compte du poireau, fait avant la lecture (qui part alors avec `skipSync`).
  final _releve = Releve();

  @override
  void initState() {
    super.initState();
    _choisir(widget.leekId);
  }

  @override
  void dispose() {
    _releve.dispose();
    super.dispose();
  }

  /// Poireau choisi : relève ses combats, puis lit l'évolution. Sans poireau : liste des poireaux, puis le premier.
  Future<void> _choisir(int? leekId) async {
    setState(() {
      _leekId = leekId;
      _loading = true;
      _error = null;
    });
    if (leekId != null) {
      await _releve.lancer({'leekId': leekId});
      if (!mounted || _leekId != leekId) return;
    }
    await _load();
  }

  /// « Actualiser » : relève les combats, et relit l'évolution si des combats ont été rangés.
  Future<void> _actualiser() async {
    final id = _leekId;
    if (id == null) return;
    final b = await _releve.lancer({'leekId': id});
    if (mounted && _leekId == id && b.updated > 0) await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = Map<String, dynamic>.from(
        await callServer('versionHistory', {
          'leekId': _leekId ?? 0,
          'skipSync': true,
        }, const Duration(minutes: 2)) as Map,
      );
      if (!mounted) return;
      // Ordre du serveur : celui de l'onglet Équipe (comptes par nom, puis niveau décroissant).
      final leeks = ((r['leeks'] as List?) ?? const []).cast<Map>().toList();
      if (r['history'] == null && _leekId == null && leeks.isNotEmpty) {
        _leeks = leeks;
        return await _choisir(leeks.first['id'] as int);
      }
      setState(() {
        _leeks = leeks;
        _history = r['history'] as Map?;
        _loading = false;
      });
    } catch (e) {
      // Journalisé par EtatErreur à l'affichage (et par callServer pour une erreur de la fonction).
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Évolution des versions'),
        actions: const [MenuCompte()],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_leeks.length > 1)
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final l in _leeks)
                      ChoiceChip(
                        label: Text('${l['name']}'),
                        selected: l['id'] == _leekId,
                        onSelected: _loading
                            ? null
                            : (_) => _choisir(l['id'] as int),
                      ),
                  ],
                ),
              BandeauReleve(releve: _releve, onActualiser: _actualiser),
              const SizedBox(height: 12),
              if (_loading)
                const EtatChargement(message: 'Lecture des combats…')
              else if (_error != null)
                EtatErreur(
                  'Évolution illisible.',
                  detail: _error,
                  onRetry: _load,
                )
              else if (_history == null ||
                  ((_history!['versions'] as List?) ?? const []).isEmpty)
                EtatVide(
                  _history?['since'] is num
                      ? 'Aucun combat depuis la reprise du ${_date(_history!['since'] as num)} pour ce poireau.'
                      : 'Aucun combat compté pour ce poireau.',
                )
              else
                ..._contenu(context),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _contenu(BuildContext context) {
    final theme = Theme.of(context);
    final h = _history!;
    final versions = ((h['versions'] as List?) ?? const []).cast<Map>();
    final last = versions.last;
    final prev = versions.length > 1 ? versions[versions.length - 2] : null;
    final leekName =
        '${_leeks.where((l) => l['id'] == _leekId).firstOrNull?['name'] ?? ''}';
    final comparaison = verdictComparaison(last, prev);
    return [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${nomVersion(last)}, en jeu depuis le ${_date(last['from'] as num)}',
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                verdictSerie(last['all'] as Map),
                style: theme.textTheme.bodyLarge,
              ),
              if (comparaison != null) ...[
                const SizedBox(height: 6),
                Text(comparaison, style: theme.textTheme.bodyLarge),
              ],
            ],
          ),
        ),
      ),
      // Revue repliée en tête : accessible sans faire défiler ; gardée en vie repliée (appel en cours, relevé).
      if (last['key'] != 'inconnue' && _leekId != null)
        Card(
          child: ExpansionTile(
            leading: const Icon(HqIcons.claude),
            title: const Text('Revue par Claude'),
            subtitle: Text(
              'Verdict et 3 failles au plus pour la ${nomVersion(last).toLowerCase()}, lus dans ses combats.',
            ),
            maintainState: true,
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              RevueCombats(
                leekId: _leekId!,
                leekName: leekName,
                version: last['key'] as String,
              ),
            ],
          ),
        ),
      _TalentCarte(h),
      for (final (i, v) in versions.indexed.toList().reversed)
        _VersionCarte(v, prev: i > 0 ? versions[i - 1] : null),
      const _Methode(),
    ];
  }
}

class _VersionCarte extends StatelessWidget {
  const _VersionCarte(this.v, {this.prev});
  final Map v;
  final Map? prev;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final comparaison = verdictComparaison(v, prev);
    Widget ligne(String label, Map? t) {
      if (t == null || (t['n'] as num? ?? 0) == 0) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: '$label : ',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              TextSpan(text: verdictSerie(t)),
            ],
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(nomVersion(v), style: theme.textTheme.titleMedium),
            Text(
              'Du ${_date(v['from'] as num)} au ${_date(v['to'] as num)} · ${entier(((v['all'] as Map)['n'] as num))} combats comptés',
              style: theme.textTheme.bodySmall,
            ),
            if ('${v['title']}'.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text('${v['title']}', style: theme.textTheme.bodyMedium),
            ],
            ligne('Solo', v['solo'] as Map?),
            ligne('Fermier', v['fermier'] as Map?),
            ligne('En équipe', v['equipe'] as Map?),
            if (comparaison != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(comparaison),
              ),
          ],
        ),
      ),
    );
  }
}

/// Talent du poireau combat après combat, sur fond des périodes de chaque version.
class _TalentCarte extends StatelessWidget {
  const _TalentCarte(this.h);
  final Map h;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final points = ((h['talent'] as List?) ?? const []).cast<Map>();
    if (points.length < 2) return const SizedBox.shrink();
    final versions = ((h['versions'] as List?) ?? const []).cast<Map>();
    final first = (points.first['talent'] as num).round();
    final last = (points.last['talent'] as num).round();
    final diff = last - first;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Talent depuis la reprise',
              style: theme.textTheme.titleMedium,
            ),
            Text(
              'De $first à $last (${diff >= 0 ? '+' : ''}$diff). Chaque bande de couleur est la période d\'une version (trait et numéro au début). '
              'Le talent suit les résultats avec retard : une version qui vient d\'arriver hérite du talent de la précédente.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            _TalentZoom(points: points, versions: versions),
          ],
        ),
      ),
    );
  }
}

/// Courbe du talent zoomable sur l'axe du temps : pincement ou glisser (doigt, souris), molette (PC), double appui
/// pour revenir à toute la période.
class _TalentZoom extends StatefulWidget {
  const _TalentZoom({required this.points, required this.versions});
  final List<Map> points;
  final List<Map> versions;

  @override
  State<_TalentZoom> createState() => _TalentZoomState();
}

class _TalentZoomState extends State<_TalentZoom> {
  /// Période affichée (secondes), null : toute la période.
  double? _a, _b;
  double _startA = 0, _startB = 0;
  double _width = 1;

  double get _t0 => (widget.points.first['date'] as num).toDouble();
  double get _t1 =>
      math.max(_t0 + 1, (widget.points.last['date'] as num).toDouble());

  /// Une heure au plus serré.
  static const _minSpan = 3600.0;

  void _set(double a, double b) {
    final full = _t1 - _t0;
    var span = (b - a).clamp(math.min(_minSpan, full), full);
    var na = a + ((b - a) - span) / 2;
    na = na.clamp(_t0, _t1 - span);
    setState(() {
      if (span >= full - 1) {
        _a = _b = null;
      } else {
        _a = na;
        _b = na + span;
      }
    });
  }

  /// Zoom de `factor` (< 1 : rapproché) autour de la position `dx` dans le graphique.
  void _zoom(double factor, double dx, double a, double b) {
    final frac = ((dx - _TalentPainter.left) / (_width - _TalentPainter.left))
        .clamp(0.0, 1.0);
    final at = a + (b - a) * frac;
    _set(at - (at - a) * factor, at + (b - at) * factor);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final a = _a ?? _t0, b = _b ?? _t1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                _a == null
                    ? 'Pince ou fais tourner la molette pour zoomer sur une période.'
                    : 'Du ${_dateHeure(a)} au ${_dateHeure(b)} · double appui pour tout revoir.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (_a != null)
              IconButton(
                tooltip: 'Toute la période',
                icon: const Icon(Icons.zoom_out_map),
                onPressed: () => setState(() => _a = _b = null),
              ),
          ],
        ),
        const SizedBox(height: 4),
        LayoutBuilder(
          builder: (context, box) {
            _width = box.maxWidth;
            return Listener(
              onPointerSignal: (e) {
                if (e is PointerScrollEvent) {
                  // La molette zoome le graphique au lieu de faire défiler la page.
                  GestureBinding.instance.pointerSignalResolver.register(e, (
                    ev,
                  ) {
                    final s = ev as PointerScrollEvent;
                    _zoom(
                      math.pow(1.0015, s.scrollDelta.dy).toDouble(),
                      s.localPosition.dx,
                      _a ?? _t0,
                      _b ?? _t1,
                    );
                  });
                }
              },
              child: GestureDetector(
                onDoubleTap: () => setState(() => _a = _b = null),
                onScaleStart: (_) {
                  _startA = _a ?? _t0;
                  _startB = _b ?? _t1;
                },
                onScaleUpdate: (d) {
                  final span = _startB - _startA;
                  final perPx = span / (_width - _TalentPainter.left);
                  if (d.pointerCount > 1 && d.horizontalScale > 0) {
                    final factor = 1 / d.horizontalScale;
                    final frac =
                        ((d.localFocalPoint.dx - _TalentPainter.left) /
                                (_width - _TalentPainter.left))
                            .clamp(0.0, 1.0);
                    final at = _startA + span * frac;
                    _set(
                      at - (at - _startA) * factor,
                      at + (_startB - at) * factor,
                    );
                  } else {
                    // Glisser : déplace la période (le doigt tire la courbe).
                    final a0 = _a ?? _t0, b0 = _b ?? _t1;
                    final dt = -d.focalPointDelta.dx * perPx;
                    _set(a0 + dt, b0 + dt);
                  }
                },
                child: SizedBox(
                  height: 220,
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: _TalentPainter(
                      points: widget.points,
                      versions: widget.versions,
                      a: a,
                      b: b,
                      line: theme.colorScheme.primary,
                      bands: [
                        theme.colorScheme.primaryContainer.withValues(
                          alpha: 0.55,
                        ),
                        theme.colorScheme.secondaryContainer.withValues(
                          alpha: 0.25,
                        ),
                      ],
                      marker: theme.colorScheme.outline,
                      text: theme.textTheme.bodySmall!.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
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

/// « 5/12 14h » : jour, mois et heure (secondes depuis l'époque).
String _dateHeure(num s) {
  final d = DateTime.fromMillisecondsSinceEpoch((s * 1000).round());
  return '${d.day}/${d.month} ${d.hour}h';
}

class _TalentPainter extends CustomPainter {
  _TalentPainter({
    required this.points,
    required this.versions,
    required this.a,
    required this.b,
    required this.line,
    required this.bands,
    required this.marker,
    required this.text,
  });
  final List<Map> points;
  final List<Map> versions;

  /// Période affichée (secondes).
  final double a, b;
  final Color line;
  final List<Color> bands;
  final Color marker;
  final TextStyle text;

  static const left = 40.0;

  TextPainter _tp(String s) => TextPainter(
    text: TextSpan(text: s, style: text),
    textDirection: TextDirection.ltr,
  )..layout();

  void _label(Canvas c, String s, Offset at, {bool right = false}) {
    final tp = _tp(s);
    tp.paint(c, right ? at - Offset(tp.width, 0) : at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    const bottom = 18.0, top = 18.0;
    final w = size.width - left, hgt = size.height - bottom - top;
    final span = math.max(1.0, b - a);
    double x(num t) => left + w * ((t - a) / span);
    // Échelle du talent sur les points visibles (et leurs voisins, pour la courbe qui entre et sort).
    final visibles = <double>[];
    for (final (i, p) in points.indexed) {
      final t = (p['date'] as num).toDouble();
      final next = i + 1 < points.length
          ? (points[i + 1]['date'] as num).toDouble()
          : t;
      final prev = i > 0 ? (points[i - 1]['date'] as num).toDouble() : t;
      if (next >= a && prev <= b) {
        visibles.add((p['talent'] as num).toDouble());
      }
    }
    if (visibles.isEmpty) return;
    var lo = visibles.reduce(math.min), hi = visibles.reduce(math.max);
    if (hi - lo < 20) {
      lo -= 10;
      hi += 10;
    }
    double y(num v) => top + hgt * (1 - (v - lo) / (hi - lo));
    final zone = Rect.fromLTRB(left, top, left + w, top + hgt);

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(left, 0, left + w, size.height));
    var dernierLabel = -double.infinity;
    for (final (i, v) in versions.indexed) {
      final from = x(v['from'] as num);
      final to = i + 1 < versions.length
          ? x(versions[i + 1]['from'] as num)
          : left + w;
      if (to < left || from > left + w) continue;
      canvas.drawRect(
        Rect.fromLTRB(from, top, to, top + hgt),
        Paint()..color = bands[i % bands.length],
      );
      // Trait au début de chaque version ; numéro au-dessus, sauf s'il chevauche le précédent.
      canvas.drawLine(
        Offset(from, top),
        Offset(from, top + hgt),
        Paint()
          ..color = marker
          ..strokeWidth = 1,
      );
      final tp = _tp(v['number'] is num ? '${v['number']}' : '?');
      final lx = math.max(from + 2, left + 2);
      if (lx >= dernierLabel + 4) {
        tp.paint(canvas, Offset(lx, 0));
        dernierLabel = lx + tp.width;
      }
    }
    final path = Path();
    for (final (i, p) in points.indexed) {
      final o = Offset(x(p['date'] as num), y(p['talent'] as num));
      i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
    }
    canvas.clipRect(zone.inflate(2));
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.restore();

    _label(canvas, '${hi.round()}', Offset(left - 4, top - 6), right: true);
    _label(
      canvas,
      '${lo.round()}',
      Offset(left - 4, top + hgt - 8),
      right: true,
    );
    final court = span < 3 * 86400;
    _label(
      canvas,
      court ? _dateHeure(a) : _date(a),
      Offset(left, top + hgt + 2),
    );
    _label(
      canvas,
      court ? _dateHeure(b) : _date(b),
      Offset(left + w, top + hgt + 2),
      right: true,
    );
  }

  @override
  bool shouldRepaint(_TalentPainter old) =>
      old.points != points ||
      old.versions != versions ||
      old.a != a ||
      old.b != b;
}

class _Methode extends StatelessWidget {
  const _Methode();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: ExpansionTile(
        title: const Text('Comment lire ces chiffres'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final s in const [
            'Victoires attendues : avant chaque combat, le talent des deux camps donne une chance de gagner '
                '(talent égal : une chance sur deux). On additionne ces chances : c\'est le nombre de victoires '
                'qu\'une IA « normale » aurait obtenu face aux mêmes adversaires. Un match nul compte une demi-victoire.',
            'Le hasard : même une IA inchangée gagne parfois plus, parfois moins que prévu. La marge (±) dit jusqu\'où '
                'le hasard peut aller. Un écart plus grand que la marge est un vrai changement.',
            'Il faut au moins 20 combats par version pour juger ; en dessous, les chiffres sont donnés pour '
                'information.',
            'Ne sont pas comptés : les combats de test, les battle royales et les combats entre tes propres '
                'poireaux.',
            'Le talent bouge lentement : il suit les résultats avec retard. C\'est pourquoi on compare les victoires '
                'aux victoires attendues, et pas la courbe du talent seule.',
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(s, style: theme.textTheme.bodyMedium),
            ),
        ],
      ),
    );
  }
}
