import '../../core/icones.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../../core/versions.dart';
import '../reglages/menu_compte.dart';
import '../stats/stats.dart' show versionRapport;
import 'comparaison.dart';
import 'fight_tile.dart';
import 'rejeu.dart';

/// Lecture d'un combat en phrases simples, tirée des indicateurs (`fight/get`) et du rapport du journal de l'IA
/// (`analyzeFight`). Fonction pure, testée par `test/analyse_combat_test.dart`.
class LectureCombat {
  LectureCombat({
    required this.resume,
    required this.bien,
    required this.moinsBien,
    required this.coupuresJeu,
    required this.ecourtees,
    required this.nonDistinguees,
    required this.bugs,
  });
  final List<String> resume;
  final List<String> bien;
  final List<String> moinsBien;

  /// Tours perdus : le jeu a coupé l'IA (`gameCuts`).
  final List<String> coupuresJeu;

  /// Recherches arrêtées par l'IA pour tenir son budget (`searchCuts`) : normal.
  final List<String> ecourtees;

  /// Rapport d'avant la distinction (`cuts`, `interruptions`) : coupures sans sorte connue. Vide pour un rapport récent.
  final List<String> nonDistinguees;
  final List<String> bugs;
}

/// « 1 240 » : entier avec une espace pour les milliers.
String entier(num v) {
  final s = v.round().abs().toString();
  final b = StringBuffer(v < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(' ');
    b.write(s[i]);
  }
  return b.toString();
}

/// « 3 », « 3 et 5 », « 3, 5 et 8 » ; au-delà de 8 tours, les 8 premiers puis « … ».
String listeTours(List<int> t) {
  final l = [...t]..sort();
  if (l.length == 1) return '${l.first}';
  final shown = l.take(8).map((x) => '$x').toList();
  if (l.length > 8) return '${shown.join(', ')}…';
  return '${shown.sublist(0, shown.length - 1).join(', ')} et ${shown.last}';
}

String _s(int n, String mot) => n > 1 ? '$n ${mot}s' : '$n $mot';

LectureCombat lireCombat(Map f, Map ind, Map? report) {
  final result = f['result'];
  final leeks = ((ind['leeks'] as List?) ?? const []).cast<Map>();
  final several = leeks.length > 1;
  final turns = (ind['turns'] as num?)?.toInt() ?? 0;
  final enemy = ind['enemyLifePct'];
  final entities = ((report?['entities'] as List?) ?? const []).cast<Map>();
  List<Map> linesOf(String name, {bool summons = false}) => [
    for (final e in entities)
      if (summons
          ? e['summonOf'] == name
          : e['summonOf'] == null && e['name'] == name)
        ...((e['turns'] as List?) ?? const []).cast<Map>(),
  ];

  final resume = <String>[
    switch (result) {
      'win' => 'Victoire en ${_s(turns, 'tour')}.',
      'loss' =>
        'Défaite en ${_s(turns, 'tour')}'
            '${enemy is num && enemy > 0 ? ' : il restait $enemy % de vie à l\'adversaire le plus touché' : ''}.',
      _ =>
        ind['turnLimit'] == true
            ? 'Match nul : le combat s\'est arrêté à la limite de tours.'
            : 'Match nul en ${_s(turns, 'tour')}.',
    },
  ];
  final bien = <String>[];
  final moins = <String>[];
  for (final l in leeks) {
    final name = '${l['name']}';
    final who = several ? '$name : ' : '';
    resume.add(
      '$name a infligé ${entier(l['dmgOut'] as num? ?? 0)} dégâts et en a reçu ${entier(l['dmgIn'] as num? ?? 0)}'
      '${(l['healIn'] as num? ?? 0) > 0 ? ', et a été soigné de ${entier(l['healIn'] as num)} PV' : ''}.',
    );
    if (l['deathTurn'] != null) {
      resume.add('$name est mort au tour ${l['deathTurn']}.');
    }
    final mine = linesOf(name);
    if (mine.isEmpty) continue;
    final best = mine.reduce(
      (a, b) => (b['dealt'] as num) > (a['dealt'] as num) ? b : a,
    );
    if ((best['dealt'] as num) > 0) {
      bien.add(
        '${who}meilleur tour : le tour ${best['turn']}, avec ${entier(best['dealt'] as num)} dégâts infligés.',
      );
    }
    final full = mine.where((t) => t['tpUsed'] == t['tpMax']).length;
    if (full > 0) {
      bien.add(
        '${who}tous les PT dépensés à $full tour${full > 1 ? 's' : ''} sur ${mine.length}.',
      );
    }
    final wasted = [
      for (final t in mine)
        if ((t['tpMax'] as num) > (t['tpUsed'] as num)) t,
    ];
    if (wasted.isNotEmpty) {
      final lost = wasted.fold<num>(
        0,
        (a, t) => a + (t['tpMax'] as num) - (t['tpUsed'] as num),
      );
      moins.add(
        '$who${entier(lost)} PT non dépensés en tout, '
        'aux tours ${listeTours([for (final t in wasted) (t['turn'] as num).toInt()])}.',
      );
    }
    final dry = [
      for (final t in mine)
        if (t['dealt'] == 0 && (t['turn'] as num) > 1)
          (t['turn'] as num).toInt(),
    ];
    if (dry.isNotEmpty) {
      moins.add(
        '${who}aucun dégât infligé ${dry.length > 1 ? 'aux tours' : 'au tour'} ${listeTours(dry)}.',
      );
    }
    final bulbs = linesOf(name, summons: true);
    final bulbDealt = bulbs.fold<num>(0, (a, t) => a + (t['dealt'] as num));
    if (bulbDealt > 0) {
      bien.add('${who}les bulbes ont infligé ${entier(bulbDealt)} dégâts.');
    }
  }
  if (result == 'loss' && enemy is num && enemy > 0 && enemy <= 20) {
    moins.add(
      'La défaite s\'est jouée de peu : l\'adversaire n\'avait plus que $enemy % de vie.',
    );
  }

  final coupuresJeu = <String>[];
  final ecourtees = <String>[];
  final nonDistinguees = <String>[];
  final bugs = <String>[];
  List<Map> ev(String k) => ((report?[k] as List?) ?? const []).cast<Map>();
  List<int> tours(Map e) => ((e['turns'] as List?) ?? const [])
      .map((x) => (x as num).toInt())
      .toList();
  String auxTours(List<int> t) =>
      '${t.length > 1 ? 'aux tours' : 'au tour'} ${listeTours(t)}';
  // Coupures du jeu : une par tour perdu et par entité, regroupées par entité.
  final perdus = <String, List<int>>{};
  for (final e in ev('gameCuts')) {
    final t = e['turn'];
    if (t is num) perdus.putIfAbsent('${e['who']}', () => []).add(t.toInt());
  }
  for (final p in perdus.entries) {
    coupuresJeu.add(
      'Le jeu a coupé ${p.key} ${auxTours(p.value)} : trop d\'opérations, tour perdu, module rechargé. '
      'À corriger dans le code de l\'IA.',
    );
  }
  final searchCuts = ev('searchCuts');
  if (searchCuts.isNotEmpty) {
    final t = {for (final e in searchCuts) ...tours(e)}.toList();
    ecourtees.add(
      'L\'IA a écourté sa recherche ${auxTours(t)} pour tenir son budget d\'opérations, '
      'et joué le meilleur plan trouvé. C\'est normal.',
    );
  }
  // Rapport d'avant la distinction : ses coupures ne disent pas leur sorte.
  if (report != null && report['gameCuts'] is! List) {
    final old = [...ev('cuts'), ...ev('interruptions')];
    if (old.isNotEmpty) {
      final t = {for (final e in old) ...tours(e)}.toList();
      nonDistinguees.add(
        'Coupures ${auxTours(t)}, non distinguées : ce journal a été analysé avant la séparation '
        'entre recherches écourtées et coupures du jeu.',
      );
    }
  }
  for (final e in ev('errors')) {
    final t = tours(e);
    bugs.add(
      '${e['who']}, ${t.length > 1 ? 'tours' : 'tour'} ${listeTours(t)} : ${e['text']}'
      '${(e['count'] as num? ?? 1) > 1 ? ' (${e['count']} fois)' : ''}',
    );
  }
  final warnings = ev('warnings');
  if (warnings.isNotEmpty) {
    final n = warnings.fold<num>(0, (a, e) => a + (e['count'] as num? ?? 1));
    bugs.add(
      '${entier(n)} avertissement${n > 1 ? 's' : ''} du jeu sur le code de l\'IA (voir le détail).',
    );
  }
  List<String> cap(List<String> l) => [
    for (final x in l) x.isEmpty ? x : x[0].toUpperCase() + x.substring(1),
  ];
  return LectureCombat(
    resume: resume,
    bien: cap(bien),
    moinsBien: cap(moins),
    coupuresJeu: coupuresJeu,
    ecourtees: ecourtees,
    nonDistinguees: nonDistinguees,
    bugs: bugs,
  );
}

/// Où est rangé le rapport d'un combat de `fights` déjà analysé : `combat` (rapport complet encore dans le combat, écrit
/// avant `fightReports`), `aPart` (résumé dans le combat, rapport complet dans `fightReports/{id}`), ou null (pas
/// d'analyse, ou indicateurs absents). Un combat de test garde son rapport dans `testFights` : null.
enum RapportRange { combat, aPart }

RapportRange? rapportRange(Map f) {
  final r = f['fightReport'];
  if (f['test'] == true || r is! Map || f['indicators'] is! Map) return null;
  return r['tp'] is List ? RapportRange.aPart : RapportRange.combat;
}

/// Le combat a une analyse rangée (rapport du journal de l'IA) : la page d'analyse l'ouvre sans relancer l'analyse.
bool combatAnalyse(Map f) => rapportRange(f) != null;

/// Page « Analyse du combat » : résumé, ce qui a marché, ce qui a moins bien marché, coupures du jeu, recherches écourtées, bugs, puis le tour par
/// tour de chaque poireau et de ses bulbes. Un combat déjà analysé (`rapportRange`) est lu dans Firestore : indicateurs du
/// combat et rapport complet de `fightReports/{id}`, sans appel au serveur, s'il est à la version courante. Sinon, ou sur
/// « Réanalyser », les données viennent d'`analyzeFight`, qui les range ; un combat de test (`f['test']`) est lu dans
/// `testFights` par le serveur.
class AnalyseCombatPage extends StatefulWidget {
  const AnalyseCombatPage(
    this.f, {
    super.key,
    required this.catalog,
    this.adversaire = false,
  });
  final Map f;
  final Map<String, dynamic> catalog;

  /// Combat de test contre un de nos poireaux : analyse du camp adverse (son journal) au lieu du nôtre.
  final bool adversaire;

  @override
  State<AnalyseCombatPage> createState() => _AnalyseCombatPageState();
}

class _AnalyseCombatPageState extends State<AnalyseCombatPage> {
  Map? _ind;
  Map? _report;
  String? _logsError;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Analyse rangée du combat à la version courante (`versionRapport`), lue sans relancer l'analyse : (indicateurs,
  /// rapport complet), ou null. Une version antérieure, ou une lecture refusée, rend null : `analyzeFight` prend le relais.
  Future<(Map, Map)?> _rangee() async {
    final f = widget.f;
    if (widget.adversaire) return null;
    final resume = f['fightReport'];
    if (resume is! Map || resume['version'] != versionRapport) return null;
    switch (rapportRange(f)) {
      case RapportRange.combat:
        return (f['indicators'] as Map, resume);
      case RapportRange.aPart:
        try {
          final d = await FirebaseFirestore.instance
              .doc('fightReports/${f['id']}')
              .get();
          final report = d.data()?['report'];
          return report is Map && report['version'] == versionRapport
              ? (f['indicators'] as Map, report)
              : null;
        } catch (e, s) {
          // Permission refusée ou document absent : journalisé, l'analyse passe par le serveur.
          debugPrint('Analyse rangée du combat ${f['id']} illisible : $e\n$s');
          return null;
        }
      case null:
        return null;
    }
  }

  /// `force` (« Réanalyser ») : l'analyse rangée n'est pas lue, `analyzeFight` refait l'analyse.
  Future<void> _load({bool force = false}) async {
    setState(() {
      _error = null;
      if (force) _ind = null;
    });
    try {
      final rangee = force ? null : await _rangee();
      if (rangee != null) {
        if (mounted) {
          setState(() {
            _ind = rangee.$1;
            _report = rangee.$2;
            _logsError = null;
          });
        }
        return;
      }
      final r = Map<String, dynamic>.from(
        await callServer('analyzeFight', {
          'fightId': widget.f['id'],
          if (widget.f['test'] == true) 'test': true,
          if (widget.adversaire) 'side': 'opponent',
          if (force) 'force': true,
        }, const Duration(minutes: 2)) as Map,
      );
      if (!mounted) return;
      setState(() {
        _ind = r['indicators'] as Map?;
        _report = r['report'] as Map?;
        _logsError = r['logsError'] as String?;
      });
    } catch (e) {
      // Journalisé par EtatErreur à l'affichage (et par callServer pour une erreur de la fonction).
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.f;
    // Vu de l'adversaire, une victoire de notre camp est sa défaite.
    final result = !widget.adversaire
        ? f['result']
        : switch (f['result']) {
            'win' => 'loss',
            'loss' => 'win',
            final r => r,
          };
    final (icon, label) = resultLabel(result);
    final nom = (f['opponent'] as Map?)?['name'];
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.adversaire
              ? 'Analyse de l\'adversaire $nom · $label'
              : 'Analyse du combat · $label',
        ),
        actions: [
          if (lecteurPossible(f))
            IconButton(
              tooltip: 'Voir le combat',
              icon: const Icon(HqIcons.voirCombat),
              onPressed: () => ouvrirLecteurCombat(context, f),
            ),
          if (!widget.adversaire)
            TextButton.icon(
              icon: const Icon(HqIcons.reanalyser),
              label: const Text('Réanalyser'),
              onPressed: _ind == null && _error == null
                  ? null
                  : () => _load(force: true),
            ),
          const MenuCompte(),
        ],
      ),
      body: _error != null
          ? EtatErreur('Analyse impossible.', detail: _error, onRetry: _load)
          : _ind == null
          ? const EtatChargement(
              message: 'Lecture du combat et du journal de l\'IA…',
            )
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: _body(context, icon),
              ),
            ),
    );
  }

  /// Profil du ou des adversaires au moment du combat (niveau, talent, caractéristiques, équipement) et leur talent total.
  /// Vu de l'adversaire (combat de test), l'autre camp est le nôtre.
  Widget _adversaires(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final camp = ((widget.f[widget.adversaire ? 'us' : 'them'] as List?) ?? [])
        .whereType<Map>()
        .toList();
    if (camp.isEmpty) return const SizedBox.shrink();
    final total = talentTotal(camp);
    final nous = talentTotal(
      ((widget.f[widget.adversaire ? 'them' : 'us'] as List?) ?? [])
          .whereType<Map>()
          .toList(),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const TalentIcon(),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  [
                    camp.length > 1 ? 'Adversaires' : 'Adversaire',
                    if (total != null)
                      'talent ${camp.length > 1 ? 'total ' : ''}$total',
                    if (total != null && nous != null)
                      'nous $nous (${nous >= total ? '+' : '−'}${(nous - total).abs()})',
                  ].join(' · '),
                  style: theme.textTheme.titleMedium,
                ),
              ),
              if (esperanceVictoire(widget.f, adversaire: widget.adversaire)
                  case final e?)
                Tooltip(
                  message:
                      'Score attendu d\'après les talents avant le combat (formule Elo) : '
                      'victoire 1, nul ½. Talent moyen de chaque camp, ou talent des fermiers en combat fermier.',
                  child: Pastille(
                    'espérance de victoire ${(e * 100).round()} %',
                    color: e >= 0.5 ? lw.winText : lw.lossText,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          for (final x in camp) FicheCombattant(x),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, IconData icon) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final f = widget.f;
    final lecture = lireCombat(f, _ind!, _report);
    final style = lw.result(f['result']);
    final version = f['aiVersion'] as Map?;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: style.background,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, color: style.text, size: 28),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        lecture.resume.first,
                        style: theme.textTheme.titleLarge?.copyWith(
                          color: style.text,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final s in lecture.resume.skip(1))
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(s, style: theme.textTheme.bodyLarge),
                  ),
              ],
            ),
          ),
        ),
        _adversaires(context),
        if (_logsError != null)
          _Bloc(
            icon: Icons.info_outline,
            color: theme.colorScheme.onSurfaceVariant,
            title: 'Journal de l\'IA',
            lines: [
              '$_logsError Le tour par tour, les coupures et les bugs ne sont pas disponibles.',
            ],
          ),
        _Bloc(
          icon: Icons.thumb_up_alt_outlined,
          color: lw.winText,
          title: 'Ce qui a bien marché',
          lines: lecture.bien,
          vide: 'Rien de notable.',
        ),
        _Bloc(
          icon: Icons.report_outlined,
          color: lw.draw,
          title: 'Ce qui a moins bien marché',
          lines: lecture.moinsBien,
          vide: 'Rien de notable.',
        ),
        if (_logsError == null) ...[
          if (lecture.nonDistinguees.isNotEmpty)
            _Bloc(
              icon: Icons.content_cut,
              color: theme.colorScheme.onSurfaceVariant,
              title: 'Coupures (non distinguées)',
              lines: lecture.nonDistinguees,
              detail: [
                for (final e in [
                  ...((_report?['cuts'] as List?) ?? const []),
                  ...((_report?['interruptions'] as List?) ?? const []),
                ].cast<Map>())
                  'Tour${(e['turns'] as List).length > 1 ? 's' : ''} ${listeTours((e['turns'] as List).cast<int>())} · ${e['who']} : ${e['text']}',
              ],
            )
          else ...[
            _Bloc(
              icon: Icons.warning_amber_outlined,
              color: lecture.coupuresJeu.isEmpty
                  ? theme.colorScheme.onSurfaceVariant
                  : lw.lossText,
              title: 'Coupures du jeu',
              lines: lecture.coupuresJeu,
              vide: 'Aucune coupure du jeu : aucun tour perdu.',
              detail: [
                for (final e
                    in ((_report?['gameCuts'] as List?) ?? const [])
                        .cast<Map>())
                  'Tour ${e['turn']} · ${e['who']} · ${((e['sources'] as List?) ?? const []).join(', ')}'
                      '${'${e['text'] ?? ''}'.isEmpty ? '' : ' : ${e['text']}'}',
              ],
            ),
            _Bloc(
              icon: Icons.content_cut,
              color: theme.colorScheme.onSurfaceVariant,
              title: 'Recherches écourtées',
              lines: lecture.ecourtees,
              vide:
                  'Aucune recherche écourtée : l\'IA a fini tous ses calculs.',
              detail: [
                for (final e
                    in ((_report?['searchCuts'] as List?) ?? const [])
                        .cast<Map>())
                  'Tour${(e['turns'] as List).length > 1 ? 's' : ''} ${listeTours((e['turns'] as List).cast<int>())} · ${e['who']} '
                      '(${e['count']} fois) : ${e['text']}',
              ],
            ),
          ],
          _Bloc(
            icon: Icons.bug_report_outlined,
            color: lw.lossText,
            title: 'Bugs possibles',
            lines: lecture.bugs,
            vide: 'Aucune erreur du jeu dans le journal de l\'IA.',
            detail: [
              for (final e
                  in ((_report?['warnings'] as List?) ?? const []).cast<Map>())
                '${e['who']}, tour ${listeTours((e['turns'] as List).cast<int>())} : ${e['text']}',
            ],
          ),
          for (final e
              in ((_report?['entities'] as List?) ?? const []).cast<Map>())
            if (((e['turns'] as List?) ?? const []).isNotEmpty) _ToursCarte(e),
        ],
        _objets(context),
        const SizedBox(height: 8),
        if (version != null)
          Text('IA : ${versionIa(version)}', style: theme.textTheme.bodySmall),
        // Suites, de la plus légère (lecture) à celle qui consomme un défi du compte.
        const SizedBox(height: 16),
        Text('Aller plus loin', style: theme.textTheme.titleMedium),
        _suite(
          context,
          'Le combat sur le site, avec son rejeu graphique. Lecture seule.',
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(HqIcons.voirSurLeekWars, size: 18),
              label: const Text('Voir sur Leek Wars'),
              onPressed: () =>
                  launchUrl(Uri.parse('https://leekwars.com/fight/${f['id']}')),
            ),
          ),
        ),
        if (!widget.adversaire && f['test'] != true && f['status'] == 'done')
          _suite(
            context,
            'Rejoue ces tours avec la version actuelle de l\'IA et montre où ses décisions changent. '
            'Calcul gratuit dans ton dépôt d\'IA, sans combat sur Leek Wars (nombre limité par jour).',
            ComparaisonVersion(f),
          ),
        if (!widget.adversaire)
          peutRejouer(f)
              ? _suite(
                  context,
                  'Relance ce combat en défi : même graine, même côté, même adversaire (avec son IA du jour). '
                  'Utilise un défi du compte.',
                  RejeuEnDefi(f),
                )
              : RejeuEnDefi(f),
      ],
    );
  }

  /// Une suite de « Aller plus loin » : ce qu'elle fait en une ligne, puis l'action.
  Widget _suite(BuildContext context, String explication, Widget action) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            explication,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          action,
        ],
      ),
    );
  }

  Widget _objets(BuildContext context) {
    final leeks = ((_ind?['leeks'] as List?) ?? const []).cast<Map>();
    final rows = [
      for (final l in leeks)
        if (((l['uses'] as Map?) ?? const {}).isNotEmpty) l,
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Armes et puces utilisées',
              style: theme.textTheme.titleMedium,
            ),
            for (final l in rows) ...[
              const SizedBox(height: 8),
              if (rows.length > 1) Text('${l['name']}'),
              Wrap(
                spacing: 12,
                runSpacing: 6,
                children: [
                  for (final u
                      in ((l['uses'] as Map).entries.toList()..sort(
                        (a, b) => (b.value as num).compareTo(a.value as num),
                      )))
                    _use(u.key as String, u.value),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _use(String key, Object? count) {
    final kind = key.startsWith('weapon') ? 'weapon' : 'chip';
    final info = widget.catalog[key] as Map?;
    return Tooltip(
      message: '${info?['name'] ?? key}',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (info != null)
            ItemImage(kind: kind, name: info['name'] as String, size: 32)
          else
            Text(key),
          Text(' ×$count'),
        ],
      ),
    );
  }
}

/// Carte d'une section : titre avec son icône, phrases, texte si vide, détail repliable.
class _Bloc extends StatelessWidget {
  const _Bloc({
    required this.icon,
    required this.color,
    required this.title,
    required this.lines,
    this.vide,
    this.detail = const [],
  });
  final IconData icon;
  final Color color;
  final String title;
  final List<String> lines;
  final String? vide;
  final List<String> detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color),
                const SizedBox(width: 8),
                Text(title, style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 8),
            if (lines.isEmpty && vide != null)
              Text(vide!, style: theme.textTheme.bodyMedium)
            else
              for (final l in lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(l, style: theme.textTheme.bodyLarge),
                ),
            if (detail.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Détail du journal'),
                children: [
                  for (final d in detail)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: SelectableText(
                        d,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Tour par tour d'un poireau ou d'un bulbe : PT dépensés (barre), PM, dégâts infligés et reçus.
class _ToursCarte extends StatelessWidget {
  const _ToursCarte(this.e);
  final Map e;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final turns = ((e['turns'] as List?) ?? const []).cast<Map>();
    final title = e['summonOf'] == null
        ? 'Tour par tour de ${e['name']}'
        : 'Tour par tour de ${e['name']} (bulbe de ${e['summonOf']})';
    return Card(
      child: ExpansionTile(
        initiallyExpanded: e['summonOf'] == null,
        title: Text(title, style: theme.textTheme.titleMedium),
        subtitle: const Text(
          'Par tour : PT dépensés (barre et chiffres), PM, dégâts infligés (+) et reçus (−). '
          'Barre verte : tous les PT dépensés.',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          for (final t in turns)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  SizedBox(width: 36, child: Text('T${t['turn']}')),
                  Expanded(
                    child: Tooltip(
                      message: t['actions'] == null || t['actions'] == ''
                          ? 'Aucune action notée'
                          : '${t['actions']}',
                      child: LinearProgressIndicator(
                        value: (t['tpMax'] as num) > 0
                            ? (t['tpUsed'] as num) / (t['tpMax'] as num)
                            : 0,
                        minHeight: 10,
                        borderRadius: BorderRadius.circular(5),
                        color: t['tpUsed'] == t['tpMax'] ? lw.winText : lw.draw,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 48,
                    child: Text(
                      '${t['tpUsed']}/${t['tpMax']}',
                      textAlign: TextAlign.end,
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${t['mpUsed']}/${t['mpMax']}',
                      textAlign: TextAlign.end,
                    ),
                  ),
                  SizedBox(
                    width: 52,
                    child: Text(
                      '+${entier(t['dealt'] as num)}',
                      textAlign: TextAlign.end,
                      style: TextStyle(color: lw.winText),
                    ),
                  ),
                  SizedBox(
                    width: 52,
                    child: Text(
                      '-${entier(t['taken'] as num)}',
                      textAlign: TextAlign.end,
                      style: TextStyle(color: lw.lossText),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
