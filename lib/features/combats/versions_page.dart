import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/etats.dart';
import '../../core/server.dart';
import '../reglages/menu_compte.dart';
import 'analyse_combat_page.dart' show entier;
import 'indicateurs.dart' show Rattrapage;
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
/// les périodes de chaque version, bilan par version (solo, équipe), revue par Claude de la dernière version.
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
  Object? _catchUp;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _leekId = widget.leekId;
    _load();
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
        }, const Duration(minutes: 2)) as Map,
      );
      if (!mounted) return;
      final leeks = ((r['leeks'] as List?) ?? const []).cast<Map>()
        ..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
      if (r['history'] == null && _leekId == null && leeks.isNotEmpty) {
        _leeks = leeks;
        _leekId = leeks.first['id'] as int;
        return await _load();
      }
      setState(() {
        _leeks = leeks;
        _history = r['history'] as Map?;
        _catchUp = r['catchUp'];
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
                            : (_) {
                                _leekId = l['id'] as int;
                                _load();
                              },
                      ),
                  ],
                ),
              if (!_loading && _error == null) Rattrapage(_catchUp),
              const SizedBox(height: 12),
              if (_loading)
                const EtatChargement(
                  message: 'Récupération des derniers combats, puis lecture…',
                )
              else if (_error != null)
                EtatErreur(
                  'Évolution illisible.',
                  detail: _error,
                  onRetry: _load,
                )
              else if (_history == null ||
                  ((_history!['versions'] as List?) ?? const []).isEmpty)
                const EtatVide(
                  'Aucun combat depuis la reprise du 27 novembre pour ce poireau.',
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
      _TalentCarte(h),
      for (final (i, v) in versions.indexed.toList().reversed)
        _VersionCarte(v, prev: i > 0 ? versions[i - 1] : null),
      const _Methode(),
      if (last['key'] != 'inconnue' && _leekId != null)
        RevueCombats(
          leekId: _leekId!,
          leekName: leekName,
          version: last['key'] as String,
        ),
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
              'De $first à $last (${diff >= 0 ? '+' : ''}$diff). Chaque bande de couleur est la période d\'une version. '
              'Le talent suit les résultats avec retard : une version qui vient d\'arriver hérite du talent de la précédente.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 200,
              child: CustomPaint(
                size: Size.infinite,
                painter: _TalentPainter(
                  points: points,
                  versions: versions,
                  line: theme.colorScheme.primary,
                  bands: [
                    theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
                    theme.colorScheme.tertiaryContainer.withValues(alpha: 0.5),
                  ],
                  text: theme.textTheme.bodySmall!.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TalentPainter extends CustomPainter {
  _TalentPainter({
    required this.points,
    required this.versions,
    required this.line,
    required this.bands,
    required this.text,
  });
  final List<Map> points;
  final List<Map> versions;
  final Color line;
  final List<Color> bands;
  final TextStyle text;

  void _label(Canvas c, String s, Offset at, {bool right = false}) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: text),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, right ? at - Offset(tp.width, 0) : at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    const left = 40.0, bottom = 18.0, top = 16.0;
    final w = size.width - left, hgt = size.height - bottom - top;
    final t0 = (points.first['date'] as num).toDouble();
    final t1 = math.max(t0 + 1, (points.last['date'] as num).toDouble());
    final talents = points.map((p) => (p['talent'] as num).toDouble());
    var lo = talents.reduce(math.min), hi = talents.reduce(math.max);
    if (hi - lo < 20) {
      lo -= 10;
      hi += 10;
    }
    double x(num t) => left + w * ((t - t0) / (t1 - t0)).clamp(0, 1);
    double y(num v) => top + hgt * (1 - (v - lo) / (hi - lo));
    for (final (i, v) in versions.indexed) {
      final from = x(v['from'] as num);
      final to = i + 1 < versions.length
          ? x(versions[i + 1]['from'] as num)
          : left + w;
      canvas.drawRect(
        Rect.fromLTRB(from, top, to, top + hgt),
        Paint()..color = bands[i % bands.length],
      );
      if (to - from > 18) {
        _label(
          canvas,
          v['number'] is num ? 'v${v['number']}' : '?',
          Offset(from + 3, 0),
        );
      }
    }
    final path = Path();
    for (final (i, p) in points.indexed) {
      final o = Offset(x(p['date'] as num), y(p['talent'] as num));
      i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    _label(canvas, '${hi.round()}', Offset(left - 4, top - 6), right: true);
    _label(
      canvas,
      '${lo.round()}',
      Offset(left - 4, top + hgt - 8),
      right: true,
    );
    _label(canvas, _date(t0), Offset(left, top + hgt + 2));
    _label(canvas, _date(t1), Offset(left + w, top + hgt + 2), right: true);
  }

  @override
  bool shouldRepaint(_TalentPainter old) =>
      old.points != points || old.versions != versions;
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
