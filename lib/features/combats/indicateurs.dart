import '../../core/icones.dart';

import 'package:material_ui/material_ui.dart';

import '../../core/etats.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import 'analyse_combat_page.dart';
import '../reglages/menu_compte.dart';
import 'releve.dart';
import 'sorte.dart';
import 'versions_page.dart';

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

/// Bouton du détail d'un combat : ouvre la page « Analyse du combat » (« Voir l'analyse » si elle est rangée).
class AnalyseCombat extends StatelessWidget {
  const AnalyseCombat(this.f, {super.key, required this.catalog});
  final Map f;
  final Map<String, dynamic> catalog;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: FilledButton.tonalIcon(
      icon: const Icon(HqIcons.analyseCombat),
      label: Text(combatAnalyse(f) ? 'Voir l\'analyse' : 'Analyser ce combat'),
      onPressed: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AnalyseCombatPage(f, catalog: catalog),
        ),
      ),
    ),
  );
}

/// Ouvre la page d'analyse des 50 derniers combats d'un poireau (fiche du poireau, écran Combats).
void ouvrirAnalyse(
  BuildContext context, {
  required int leekId,
  required String leekName,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => _AnalysePage(leekId: leekId, leekName: leekName),
  ),
);

/// Bouton « Bilan des 50 derniers combats » d'un poireau : ouvre l'analyse (choix de la version, agrégat).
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

  void _open(BuildContext context) =>
      ouvrirAnalyse(context, leekId: leekId, leekName: leekName);

  @override
  Widget build(BuildContext context) => compact
      ? IconButton(
          tooltip: 'Bilan des 50 derniers combats de $leekName',
          icon: const Icon(HqIcons.bilanCombats),
          onPressed: () => _open(context),
        )
      : OutlinedButton.icon(
          icon: const Icon(HqIcons.bilanCombats),
          label: const Text('Bilan des 50 derniers combats'),
          onPressed: () => _open(context),
        );
}

class _AnalysePage extends StatefulWidget {
  const _AnalysePage({required this.leekId, required this.leekName});
  final int leekId;
  final String leekName;

  @override
  State<_AnalysePage> createState() => _AnalysePageState();
}

class _AnalysePageState extends State<_AnalysePage> {
  /// Version choisie ; null = la dernière jouée (choix du serveur).
  String? _version;
  List<Map> _versions = [];

  /// Sorte de combat ; null : toutes (défaut).
  Sorte? _sorte;
  Map? _result;
  Object? _error;
  bool _loading = false;

  /// Relevé des combats du compte, fait avant l'analyse (qui part alors avec `skipSync`).
  final _releve = Releve();

  @override
  void initState() {
    super.initState();
    _relever();
  }

  @override
  void dispose() {
    _releve.dispose();
    super.dispose();
  }

  /// Relève les combats puis analyse : au premier passage, ou si le relevé a rangé des combats.
  Future<void> _relever() async {
    final b = await _releve.lancer({'leekId': widget.leekId});
    if (!mounted) return;
    if (_result == null || b.updated > 0) await _run();
  }

  Future<void> _run() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await callServer('analyzeFights', {
        'leekId': widget.leekId,
        'skipSync': true,
        if (_version != null) 'version': _version,
        if (_sorte != null) 'kind': _sorte!.kind,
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
    final sorte = _sorte == null
        ? 'toutes sortes de combat'
        : 'combats ${_sorte!.libelle.toLowerCase()}';
    return Scaffold(
      appBar: AppBar(
        title: Text('Bilan de ${widget.leekName}'),
        actions: const [MenuCompte()],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                'Les 50 derniers combats d\'une version, comparés entre victoires et défaites.',
                style: theme.textTheme.bodyMedium,
              ),
              BandeauReleve(releve: _releve, onActualiser: _relever),
              const SizedBox(height: 8),
              ListenableBuilder(
                listenable: _releve,
                builder: (context, _) => FiltreSorte(
                  sorte: _sorte,
                  onChanged: _loading || _releve.enCours
                      ? null
                      : (v) {
                          if (v == _sorte) return;
                          // Les versions jouées dépendent de la sorte : la dernière est reprise.
                          _sorte = v;
                          _version = null;
                          _run();
                        },
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Périmètre : $sorte${_result == null ? '' : ' · ${_result!['versionLabel']}'}.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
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
                const EtatChargement(message: 'Analyse des combats…')
              else if (_error != null)
                EtatErreur('Analyse impossible.', detail: _error, onRetry: _run)
              else if (_result == null)
                const EtatChargement(
                  message: 'Relevé des combats sur Leek Wars, puis analyse.',
                )
              else ...[
                AgregatCarte(_result!),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonalIcon(
                    icon: const Icon(HqIcons.evolutionVersions),
                    label: const Text(
                      'Évolution des versions et revue par Claude',
                    ),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => VersionsPage(leekId: widget.leekId),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Libellés des indicateurs agrégés (clés de `aggregate` côté serveur).
const _metricLabels = {
  'dmgOut': 'Dégâts infligés',
  'dmgIn': 'Dégâts reçus',
  'healIn': 'Soins reçus',
  'lifeEndPct': 'Vie à la fin (%)',
  'deathTurn': 'Tour de mort',
  'enemyLifePct': 'Vie restante de l\'adversaire (%)',
  'turns': 'Durée (tours)',
  'tpAvg': 'PT dépensés par tour',
  'tpUnderPct': 'Tours sans dépenser tous ses PT (%)',
  'mpAvg': 'PM dépensés par tour',
};

/// Constats en phrases tirés de l'agrégat d'`analyzeFights`, sans Claude : des faits chiffrés (médianes et
/// échantillons), jamais une interprétation. Un côté de moins de 20 combats est signalé comme fragile.
List<String> constats(Map r) {
  final out = <String>[];
  final wins = (r['wins'] as Map?) ?? const {};
  final losses = (r['losses'] as Map?) ?? const {};
  final nW = (wins['n'] as num?)?.toInt() ?? 0;
  final nL = (losses['n'] as num?)?.toInt() ?? 0;
  final draws = (r['draws'] as Map?) ?? const {};
  final nD = (draws['n'] as num?)?.toInt() ?? 0;
  num? med(Map side, String k) =>
      ((side['metrics'] as Map?)?[k] as Map?)?['median'] as num?;
  String ech(int n) => n < 20
      ? 'sur $n combats seulement, à prendre avec prudence'
      : 'sur $n combats';

  final win = (r['win'] as num?)?.toInt() ?? 0;
  final draw = (r['draw'] as num?)?.toInt() ?? 0;
  final loss = (r['loss'] as num?)?.toInt() ?? 0;
  // Résultat inconnu : hors du pourcentage, comme dans le décompte du serveur.
  final total = win + draw + loss;
  if (total > 0) {
    out.add(
      '${(100 * win / total).round()} % de victoires sur $total combats'
      '${draw > 0 ? ' ($win victoires, $draw nul${draw > 1 ? 's' : ''}, $loss défaites)' : ''}.',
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
                'en général (${ech(nL)}). ${enemy <= 20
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
        'Dans les défaites, le poireau meurt en général au tour ${nombre(death)}.',
      );
    }
  }
  for (final (k, label) in [
    ('dmgOut', 'Dégâts infligés'),
    ('dmgIn', 'Dégâts reçus'),
    ('healIn', 'Soins reçus'),
  ]) {
    final w = med(wins, k), l = med(losses, k), d = med(draws, k);
    if (w != null && l != null && nW > 0 && nL > 0) {
      out.add(
        '$label : ${nombre(w)} dans une victoire, '
        '${d != null && nD > 0 ? '${nombre(d)} dans un nul, ' : ''}${nombre(l)} dans une défaite, en général.',
      );
    }
  }
  final tpW = med(wins, 'tpAvg'), tpL = med(losses, 'tpAvg');
  final tpD = nD > 0 ? med(draws, 'tpAvg') : null;
  if (tpW != null && tpL != null) {
    out.add(
      'PT dépensés par tour : ${nombre(tpW)} dans une victoire, '
      '${tpD != null ? '${nombre(tpD)} dans un nul, ' : ''}${nombre(tpL)} dans une défaite, en général.',
    );
  }
  final under = med(losses, 'tpUnderPct') ?? med(wins, 'tpUnderPct');
  if (under != null && under > 0) {
    out.add(
      'Le poireau finit en général ${nombre(under)} % de ses tours sans dépenser tous ses PT '
      '(${med(losses, 'tpUnderPct') != null ? 'dans les défaites' : 'dans les victoires'}).',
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

/// Agrégat rendu par `analyzeFights` : bilan, constats en phrases, puis la valeur typique de chaque indicateur dans une
/// victoire et dans une défaite (médiane côté serveur).
class AgregatCarte extends StatelessWidget {
  const AgregatCarte(this.r, {super.key});
  final Map r;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final total = (r['total'] as num?)?.toInt() ?? 0;
    final unknown = (r['unknown'] as num?)?.toInt() ?? 0;
    final wins = (r['wins'] as Map?) ?? const {};
    final losses = (r['losses'] as Map?) ?? const {};
    final draws = (r['draws'] as Map?) ?? const {};
    num? med(Map side, String k) =>
        ((side['metrics'] as Map?)?[k] as Map?)?['median'] as num?;
    // Colonne vide (aucun combat de ce résultat) : « — » dans chaque case.
    String cell(Map side, String k) =>
        ((side['n'] as num?) ?? 0) > 0 ? nombre(med(side, k)) : '—';
    TableRow row(List<String> cells, {bool head = false}) => TableRow(
      children: [
        for (final (i, c) in cells.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
            child: Text(
              c,
              textAlign: i == 0 ? TextAlign.start : TextAlign.end,
              style: head
                  ? TextStyle(
                      fontWeight: FontWeight.bold,
                      color: i == 1
                          ? lw.winText
                          : i == cells.length - 1
                          ? lw.lossText
                          : i > 0
                          ? lw.draw
                          : null,
                    )
                  : null,
            ),
          ),
      ],
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${r['versionLabel']}', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              '$total combats : ${r['win']} victoires, ${r['draw']} nuls, ${r['loss']} défaites'
              '${unknown > 0 ? ', $unknown au résultat inconnu' : ''}.',
              style: theme.textTheme.bodyLarge,
            ),
            const SizedBox(height: 12),
            Text('Ce qu\'on remarque', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            for (final c in constats(r))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('• $c', style: theme.textTheme.bodyLarge),
              ),
            const SizedBox(height: 8),
            Text('Un combat typique', style: theme.textTheme.titleMedium),
            Text(
              'Pour chaque chiffre, la moitié des combats sont au-dessus et la moitié en dessous.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Table(
              columnWidths: const {0: FlexColumnWidth(3)},
              children: [
                row([
                  '',
                  'Victoire (${wins['n'] ?? 0})',
                  'Nul (${draws['n'] ?? 0})',
                  'Défaite (${losses['n'] ?? 0})',
                ], head: true),
                for (final e in _metricLabels.entries)
                  if (med(wins, e.key) != null ||
                      med(losses, e.key) != null ||
                      med(draws, e.key) != null)
                    row([
                      e.value,
                      cell(wins, e.key),
                      cell(draws, e.key),
                      cell(losses, e.key),
                    ]),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Pour des conseils d\'équipement, utilise « Recommandations » dans la fiche du poireau.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
