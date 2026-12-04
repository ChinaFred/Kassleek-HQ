import 'package:material_ui/material_ui.dart';

import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import 'revue.dart';

/// Nombre à la française : entier sans décimale, sinon une décimale avec virgule ; « ? » s'il manque.
String nombre(Object? v) {
  if (v is! num) return '?';
  return v == v.roundToDouble()
      ? '${v.round()}'
      : v.toStringAsFixed(1).replaceAll('.', ',');
}

/// Indicateurs d'un de nos poireaux dans un combat (`indicators.leeks`) : celui nommé, sinon le premier.
Map? indicateursDe(Map f, [String? leekName]) {
  final leeks = ((f['indicators'] as Map?)?['leeks'] as List?)?.cast<Map>();
  if (leeks == null || leeks.isEmpty) return null;
  return leeks.where((l) => l['name'] == leekName).firstOrNull ?? leeks.first;
}

/// Ligne compacte sous un combat : dégâts infligés et reçus, PT moyens sur le max, PV adverses restants à la défaite.
class IndicateursLigne extends StatelessWidget {
  const IndicateursLigne(this.f, {super.key, this.leekName});
  final Map f;
  final String? leekName;

  @override
  Widget build(BuildContext context) {
    final l = indicateursDe(f, leekName);
    if (l == null) return const SizedBox.shrink();
    final lw = LwColors.of(context);
    final enemy = (f['indicators'] as Map)['enemyLifePct'];
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          Tooltip(
            message: 'Dégâts infligés',
            child: Pastille('${nombre(l['dmgOut'])} infligés'),
          ),
          Tooltip(
            message: 'Dégâts reçus',
            child: Pastille('${nombre(l['dmgIn'])} reçus'),
          ),
          if (l['tpAvg'] != null)
            Tooltip(
              message:
                  'PT utilisés par tour, en moyenne, sur les PT du poireau',
              child: Pastille('PT ${nombre(l['tpAvg'])}/${nombre(l['tpMax'])}'),
            ),
          if (f['result'] == 'loss' && enemy is num)
            Tooltip(
              message: 'PV restants de l\'adversaire le plus entamé, en % de ses PV max',
              child: Pastille('adversaire à $enemy %', color: lw.lossText),
            ),
        ],
      ),
    );
  }
}

/// Section « Analyse » du détail d'un combat : indicateurs de chacun de nos poireaux. Sans indicateurs rangés, un
/// bouton « Analyser ce combat » télécharge le détail (`analyzeFight`) et l'affiche.
class AnalyseCombat extends StatefulWidget {
  const AnalyseCombat(this.f, {super.key, required this.catalog});
  final Map f;
  final Map<String, dynamic> catalog;

  @override
  State<AnalyseCombat> createState() => _AnalyseCombatState();
}

class _AnalyseCombatState extends State<AnalyseCombat> {
  Map? _fetched;
  bool _loading = false;
  Object? _error;

  Future<void> _analyze() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await callServer('analyzeFight', {'fightId': widget.f['id']});
      if (!mounted) return;
      setState(() {
        _fetched = Map<String, dynamic>.from((res as Map)['indicators'] as Map);
        _loading = false;
      });
    } catch (e) {
      // Journalisé par EtatErreur à l'affichage (et par callServer pour une erreur de la fonction).
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ind = _fetched ?? widget.f['indicators'] as Map?;
    final leeks = ((ind?['leeks'] as List?) ?? []).cast<Map>();
    if (ind == null || leeks.isEmpty) {
      if (_loading) {
        return const EtatChargement(
          message: 'Téléchargement du détail du combat…',
        );
      }
      if (_error != null) {
        return EtatErreur(
          'Analyse impossible.',
          detail: _error,
          onRetry: _analyze,
        );
      }
      return Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.tonalIcon(
          icon: const Icon(Icons.insights),
          label: const Text('Analyser ce combat'),
          onPressed: _analyze,
        ),
      );
    }
    final enemy = ind['enemyLifePct'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          [
            if (enemy is num)
              'Adversaire le plus entamé : $enemy % de ses PV à la fin',
            if (ind['turnLimit'] == true) 'fin à la limite de tours',
          ].join(' · '),
        ),
        for (final l in leeks) _leek(context, l),
      ],
    );
  }

  Widget _leek(BuildContext context, Map l) {
    final theme = Theme.of(context);
    final turns = l['turns'];
    final uses = ((l['uses'] as Map?) ?? {}).entries.toList()
      ..sort((a, b) => (b.value as num).compareTo(a.value as num));
    final rows = <(String, String)>[
      ('Dégâts infligés', nombre(l['dmgOut'])),
      ('Dégâts reçus', nombre(l['dmgIn'])),
      ('Soins reçus', nombre(l['healIn'])),
      ('PV à la fin', '${nombre(l['life'])} / ${nombre(l['lifeMax'])}'),
      (
        'Mort',
        l['deathTurn'] == null ? 'vivant à la fin' : 'tour ${l['deathTurn']}',
      ),
      (
        'PT utilisés par tour',
        l['tpAvg'] == null
            ? 'coût d\'un objet inconnu'
            : '${nombre(l['tpAvg'])} / ${nombre(l['tpMax'])}',
      ),
      if (l['tpUnder'] != null)
        ('Tours sous le max de PT', '${l['tpUnder']} sur $turns'),
      ('PM utilisés par tour', nombre(l['mpAvg'])),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${l['name']}', style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            Table(
              columnWidths: const {0: IntrinsicColumnWidth()},
              children: [
                for (final (k, v) in rows)
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 16, bottom: 2),
                        child: Text(k),
                      ),
                      Text(
                        v,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
              ],
            ),
            if (uses.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Objets utilisés', style: theme.textTheme.labelMedium),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final u in uses) _use(u.key as String, u.value),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Objet utilisé et son nombre d'usages ; une clé `chip_t<template>` (objet absent du catalogue) s'affiche en texte.
  Widget _use(String key, Object? count) {
    final kind = key.startsWith('weapon') ? 'weapon' : 'chip';
    final info = widget.catalog[key] as Map?;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (info != null)
          ItemImage(kind: kind, name: info['name'] as String, size: 28)
        else
          Text(key),
        Text(' ×$count'),
      ],
    );
  }
}

/// Bouton « Analyser les 50 derniers combats » d'un poireau : ouvre l'analyse (choix de la version, agrégat).
/// `compact` : icône seule (liste des poireaux de l'écran Combats).
class AnalyseBouton extends StatelessWidget {
  const AnalyseBouton({
    super.key,
    required this.leekId,
    required this.leekName,
    this.compact = false,
  });
  final int leekId;
  final String leekName;
  final bool compact;

  void _open(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _AnalyseSheet(leekId: leekId, leekName: leekName),
  );

  @override
  Widget build(BuildContext context) => compact
      ? IconButton(
          tooltip: 'Analyser les 50 derniers combats de $leekName',
          icon: const Icon(Icons.insights),
          onPressed: () => _open(context),
        )
      : OutlinedButton.icon(
          icon: const Icon(Icons.insights),
          label: const Text('Analyser les 50 derniers combats'),
          onPressed: () => _open(context),
        );
}

class _AnalyseSheet extends StatefulWidget {
  const _AnalyseSheet({required this.leekId, required this.leekName});
  final int leekId;
  final String leekName;

  @override
  State<_AnalyseSheet> createState() => _AnalyseSheetState();
}

class _AnalyseSheetState extends State<_AnalyseSheet> {
  /// Version choisie ; null = la dernière jouée (choix du serveur).
  String? _version;
  List<Map> _versions = [];
  Map? _result;
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await callServer('analyzeFights', {
        'leekId': widget.leekId,
        if (_version != null) 'version': _version,
      }, const Duration(minutes: 5));
      if (!mounted) return;
      final r = Map<String, dynamic>.from(res as Map);
      setState(() {
        _result = r;
        _version = r['version'] as String?;
        _versions = ((r['versions'] as List?) ?? []).cast<Map>();
        _loading = false;
      });
    } catch (e) {
      // Journalisé par EtatErreur à l'affichage (et par callServer pour une erreur de la fonction).
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Text(
            'Analyse des 50 derniers combats de ${widget.leekName}',
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          if (_versions.isNotEmpty)
            DropdownButton<String>(
              isExpanded: true,
              value: _version,
              onChanged: _loading
                  ? null
                  : (v) {
                      if (v == null || v == _version) return;
                      _version = v;
                      _run();
                    },
              items: [
                for (final v in _versions)
                  DropdownMenuItem(
                    value: v['key'] as String,
                    child: Text(
                      '${v['label']} (${v['count']} combats)',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 8),
          if (_loading)
            const EtatChargement(
              message: 'Analyse en cours : le détail des combats manquants est téléchargé, une minute au plus.',
            )
          else if (_error != null)
            EtatErreur('Analyse impossible.', detail: _error, onRetry: _run)
          else if (_result != null) ...[
            AgregatCarte(_result!),
            RevueCombats(
              leekId: widget.leekId,
              leekName: widget.leekName,
              version: _result!['version'] as String,
            ),
          ],
        ],
      ),
    );
  }
}

/// Libellés des indicateurs agrégés (clés de `aggregate` côté serveur).
const _metricLabels = {
  'dmgOut': 'Dégâts infligés',
  'dmgIn': 'Dégâts reçus',
  'healIn': 'Soins reçus',
  'lifeEndPct': 'PV à la fin (%)',
  'deathTurn': 'Tour de mort',
  'enemyLifePct': 'PV adverses restants (%)',
  'turns': 'Durée (tours)',
  'tpAvg': 'PT utilisés par tour',
  'tpUnderPct': 'Tours sous le max de PT (%)',
  'mpAvg': 'PM utilisés par tour',
};

/// Constats en phrases tirés de l'agrégat d'`analyzeFights`, sans Claude : des faits chiffrés (médianes et
/// échantillons), jamais une interprétation. Un côté de moins de 20 combats est signalé comme fragile.
List<String> constats(Map r) {
  final out = <String>[];
  final wins = (r['wins'] as Map?) ?? const {};
  final losses = (r['losses'] as Map?) ?? const {};
  final nW = (wins['n'] as num?)?.toInt() ?? 0;
  final nL = (losses['n'] as num?)?.toInt() ?? 0;
  num? med(Map side, String k) =>
      ((side['metrics'] as Map?)?[k] as Map?)?['median'] as num?;
  String ech(int n) => n < 20 ? '$n combats, fragile' : '$n combats';

  final total = (r['total'] as num?)?.toInt() ?? 0;
  final win = (r['win'] as num?)?.toInt() ?? 0;
  if (total > 0) {
    out.add(
      '${(100 * win / total).round()} % de victoires sur $total combats.',
    );
  }
  final noDetail = (r['noDetail'] as num?)?.toInt() ?? 0;
  if (noDetail > 0) {
    out.add(
      '$noDetail combat${noDetail > 1 ? 's' : ''} sans détail : leekwars.com ne le rend plus, '
      'ou le combat n\'implique pas ce poireau sous ce nom. Les chiffres portent sur les autres.',
    );
  }
  if (nL > 0) {
    final enemy = med(losses, 'enemyLifePct');
    if (enemy != null) {
      out.add(
        'Dans les défaites, l\'adversaire le plus entamé garde ${nombre(enemy)} % de ses PV '
                '(médiane, ${ech(nL)}). ${enemy <= 20
                    ? 'Les défaites se jouent de peu : il manque la fin.'
                    : enemy >= 60
                    ? 'Les défaites sont nettes : l\'adversaire est peu entamé.'
                    : ''}'
            .trim(),
      );
    }
    final death = med(losses, 'deathTurn');
    if (death != null) {
      out.add(
        'Dans les défaites, le poireau meurt au tour ${nombre(death)} (médiane).',
      );
    }
  }
  for (final (k, label) in [
    ('dmgOut', 'Dégâts infligés'),
    ('dmgIn', 'Dégâts reçus'),
    ('healIn', 'Soins reçus'),
  ]) {
    final w = med(wins, k), l = med(losses, k);
    if (w != null && l != null && nW > 0 && nL > 0) {
      out.add(
        '$label : ${nombre(w)} dans les victoires, ${nombre(l)} dans les défaites (médianes).',
      );
    }
  }
  final tpW = med(wins, 'tpAvg'), tpL = med(losses, 'tpAvg');
  if (tpW != null && tpL != null) {
    out.add(
      'PT utilisés par tour : ${nombre(tpW)} dans les victoires, ${nombre(tpL)} dans les défaites (médianes).',
    );
  }
  final under = med(losses, 'tpUnderPct') ?? med(wins, 'tpUnderPct');
  if (under != null && under > 0) {
    out.add(
      'Le poireau finit ${nombre(under)} % de ses tours sans dépenser tous ses PT (médiane, '
      '${med(losses, 'tpUnderPct') != null ? 'défaites' : 'victoires'}).',
    );
  }
  final limit = (r['turnLimit'] as num?)?.toInt() ?? 0;
  if (limit > 0) {
    out.add(
      '$limit combat${limit > 1 ? 's' : ''} fini${limit > 1 ? 's' : ''} à la limite de tours.',
    );
  }
  return out;
}

/// Agrégat rendu par `analyzeFights` : bilan, puis médiane et moyenne de chaque indicateur pour les défaites et les
/// victoires, chacune avec son échantillon (« fragile » sous 20).
class AgregatCarte extends StatelessWidget {
  const AgregatCarte(this.r, {super.key});
  final Map r;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lw = LwColors.of(context);
    final total = (r['total'] as num?)?.toInt() ?? 0;
    final noDetail = (r['noDetail'] as num?)?.toInt() ?? 0;
    final limit = (r['turnLimit'] as num?)?.toInt() ?? 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${r['versionLabel']}', style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                Pastille('$total combats', color: scheme.onSurface),
                if (total < 20) Pastille('fragile', color: scheme.error),
                Pastille('${r['win']} V', color: lw.winText),
                Pastille('${r['draw']} N', color: lw.draw),
                Pastille('${r['loss']} D', color: lw.lossText),
                if (noDetail > 0)
                  Pastille(
                    '$noDetail combat${noDetail > 1 ? 's' : ''} sans détail',
                    color: scheme.error,
                  ),
                if (limit > 0)
                  Pastille('$limit à la limite de tours', color: lw.draw),
              ],
            ),
            const SizedBox(height: 12),
            Text('Constats', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            for (final c in constats(r))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text('• $c'),
              ),
            Text(
              'Les recommandations (talents, armes, puces) se demandent avec le bouton « Recommandations » de la fiche du '
              'poireau ; la revue du jeu de l\'IA, avec « Lancer la revue » ci-dessous.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            _side(context, 'Défaites', r['losses'] as Map?, lw.lossText),
            const SizedBox(height: 12),
            _side(context, 'Victoires', r['wins'] as Map?, lw.winText),
          ],
        ),
      ),
    );
  }

  Widget _side(BuildContext context, String title, Map? side, Color color) {
    final theme = Theme.of(context);
    final n = (side?['n'] as num?)?.toInt() ?? 0;
    final metrics = (side?['metrics'] as Map?) ?? {};
    final head = Row(
      children: [
        Text(
          '$title ($n avec détail)',
          style: theme.textTheme.titleSmall?.copyWith(color: color),
        ),
        if (n > 0 && n < 20) ...[
          const SizedBox(width: 6),
          Pastille('fragile', color: theme.colorScheme.error),
        ],
      ],
    );
    if (n == 0) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [head, const Text('Aucun combat avec détail.')],
      );
    }
    TableRow row(List<String> cells, {bool bold = false}) => TableRow(
      children: [
        for (final (i, c) in cells.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
            child: Text(
              c,
              textAlign: i == 0 ? TextAlign.start : TextAlign.end,
              style: bold ? const TextStyle(fontWeight: FontWeight.bold) : null,
            ),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        head,
        const SizedBox(height: 4),
        Table(
          columnWidths: const {0: FlexColumnWidth(3)},
          children: [
            row(['', 'médiane', 'moyenne', 'combats'], bold: true),
            for (final e in _metricLabels.entries)
              if (metrics[e.key] is Map)
                row([
                  e.value,
                  nombre((metrics[e.key] as Map)['median']),
                  nombre((metrics[e.key] as Map)['mean']),
                  '${(metrics[e.key] as Map)['n']}',
                ]),
          ],
        ),
      ],
    );
  }
}
