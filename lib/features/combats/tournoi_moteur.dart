import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/items.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../deploiement/textes.dart';
import '../equipe/caracteristiques.dart';
import 'tournoi_cumul.dart';

/// « Tournoi d'archétypes » (administrateur, ADR-005) : analyse de sensibilité des profils et des builds sur le moteur
/// officiel. Chaque candidat (un build × un profil) joue chaque adversaire (un build et un profil choisis) sur les mêmes
/// graines. Tout se règle ici, sans toucher au code : builds (caractéristiques, armes, puces), profils (neuf poids aux
/// niveaux nommés du dépôt d'IA), adversaires et nombre de graines. `engineTournamentOptions` donne les niveaux, les
/// profils des robots de test et les plafonds ; `runEngineProbe` (mode `tournoi`) valide et lance ; le résultat suit
/// dans `engineProbes/{id}`. Invisible pour un membre.
class TournoiMoteur extends StatelessWidget {
  const TournoiMoteur({super.key});

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: FirebaseAuth.instance.currentUser?.getIdTokenResult(),
    builder: (context, snap) => snap.data?.claims?['admin'] == true
        ? const _Tournoi()
        : const SizedBox.shrink(),
  );
}

const _poids = {
  'attack': 'Attaque',
  'kill': 'Mise à mort',
  'defense': 'Défense',
  'shield': 'Bouclier',
  'selfHeal': 'Soin de soi',
  'survival': 'Survie',
  'progress': 'Avance',
  'allyHeal': 'Soin des alliés (sans effet en 1 contre 1)',
  'allyBoost': 'Renfort des alliés (sans effet en 1 contre 1)',
};

const _caracs = {
  'level': 'Niveau',
  'life': 'Vie',
  'strength': 'Force',
  'wisdom': 'Sagesse',
  'resistance': 'Résistance',
  'agility': 'Agilité',
  'science': 'Science',
  'magic': 'Magie',
  'frequency': 'Fréquence',
  'tp': 'PT',
  'mp': 'PM',
  'cores': 'Cœurs',
  'ram': 'RAM',
};

int _n(Object? v, [int d = 0]) => v is num ? v.toInt() : d;
List<int> _ids(Object? v) => [
  for (final x in (v as List? ?? const []))
    if (x is num) x.toInt(),
];
Map<String, dynamic> _copie(Map m) => {
  for (final e in m.entries)
    '${e.key}': e.value is List
        ? [...(e.value as List)]
        : e.value is Map
        ? {for (final x in (e.value as Map).entries) '${x.key}': x.value}
        : e.value,
};

/// Résumé d'un build en une ligne : caractéristiques non nulles qui le distinguent.
String _resumeBuild(Map b) => [
  'niv. ${_n(b['level'])}',
  'vie ${_n(b['life'])}',
  for (final s in const [
    'strength',
    'magic',
    'wisdom',
    'resistance',
    'science',
    'agility',
  ])
    if (_n(b[s]) > 0) '${_caracs[s]!.toLowerCase()} ${_n(b[s])}',
].join(' · ');

class _Tournoi extends StatefulWidget {
  const _Tournoi();

  @override
  State<_Tournoi> createState() => _TournoiState();
}

class _TournoiState extends State<_Tournoi> {
  // Réglages gardés tant que l'app reste ouverte : quitter l'écran ne les perd pas.
  static Map<String, dynamic>? _options;
  static int _graines = 6;
  static List<Map<String, dynamic>> _builds = [];
  static List<Map<String, dynamic>> _profils = [];

  /// Adversaires : indices `[build, profil]` dans les listes ci-dessus.
  static List<List<int>> _adversaires = [];

  /// Tournois cochés pour le cumul (identifiants ; vide : le dernier) et versions groupées ou séparées.
  static Set<String> _choisis = {};
  static bool _grouper = false;

  /// Onglet affiché : 0 résultats, 1 réglages et lancement.
  static final _onglet = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    _charger();
  }

  final _rev = ValueNotifier<int>(0);
  final _busy = ValueNotifier<bool>(false);
  final _erreur = ValueNotifier<String?>(null);
  final _chargement = ValueNotifier<String?>(null);
  late final _tournois = mine('engineProbes').snapshots();

  void _change(void Function() f) {
    f();
    _rev.value++;
  }

  /// Remplace les réglages par une configuration du serveur (défaut, ou celle d'un tournoi déjà lancé).
  void _prendre(Map config) => _change(() {
    _graines = _n(config['graines'], 6);
    _builds = [
      for (final b in (config['builds'] as List? ?? const []))
        if (b is Map) _copie(b),
    ];
    _profils = [
      for (final p in (config['profils'] as List? ?? const []))
        if (p is Map) _copie(p),
    ];
    final nb = [for (final b in _builds) '${b['nom']}'];
    final np = [for (final p in _profils) '${p['nom']}'];
    _adversaires = [
      for (final a in (config['adversaires'] as List? ?? const []))
        if (a is Map &&
            nb.contains('${a['build']}') &&
            np.contains('${a['profil']}'))
          [nb.indexOf('${a['build']}'), np.indexOf('${a['profil']}')],
    ];
  });

  Future<void> _charger() async {
    if (_options != null || _chargement.value == '') return;
    _chargement.value = '';
    try {
      final o = await callServer(
        'engineTournamentOptions',
        null,
        const Duration(minutes: 2),
      );
      final options = Map<String, dynamic>.from(o as Map);
      // Dernier tournoi lancé : ses réglages servent de point de départ, sinon ceux par défaut.
      Map? dernier;
      try {
        final docs = (await mine(
          'engineProbes',
        ).get()).docs.where((d) => d.data()['mode'] == 'tournoi').toList();
        docs.sort((a, b) => _date(b.data()).compareTo(_date(a.data())));
        final c = docs.isEmpty ? null : docs.first.data()['config'];
        if (c is Map) dernier = c;
      } catch (_) {
        // Sans lecture du dernier tournoi : réglages par défaut.
      }
      _options = options;
      _prendre(dernier ?? options['defaut'] as Map? ?? const {});
      _chargement.value = null;
    } on ServerException catch (e) {
      _chargement.value = e.texte;
    }
  }

  static DateTime _date(Map d) =>
      (d['createdAt'] as Timestamp?)?.toDate() ?? DateTime(2000);

  Map<String, dynamic> get _plafonds =>
      Map<String, dynamic>.from(_options?['plafonds'] as Map? ?? const {});

  /// Builds et profils candidats : ceux qui ne sont pas réservés aux adversaires (`seul`).
  int get _candidatsBuilds => _builds.where((b) => b['seul'] != true).length;
  int get _candidatsProfils => _profils.where((p) => p['seul'] != true).length;

  int get _combats =>
      _candidatsBuilds * _candidatsProfils * _adversaires.length * _graines;

  Map<String, dynamic> _config() => {
    'graines': _graines,
    'builds': _builds,
    'profils': _profils,
    'adversaires': [
      for (final a in _adversaires)
        {'build': _builds[a[0]]['nom'], 'profil': _profils[a[1]]['nom']},
    ],
  };

  /// « environ 4 à 9 $, 2 à 5 h » d'après le coût par combat mesuré et 8 tâches de 5 combats en parallèle.
  String _estimation(int combats) {
    final cout = (_plafonds['coutCombat'] as List? ?? const [0.009, 0.018]);
    final parTache = _n(_plafonds['combatsParTache'], 5);
    final parallele = _n(_plafonds['tachesEnParallele'], 8);
    final vagues = ((combats / parTache).ceil() / parallele).ceil();
    String h(num minutes) => minutes < 90
        ? '${minutes.round()} min'
        : '${(minutes / 60).toStringAsFixed(1).replaceAll('.', ',')} h';
    String d(num v) => v < 10
        ? v.toStringAsFixed(1).replaceAll('.', ',')
        : v.round().toString();
    return 'environ ${d(combats * (cout.first as num))} à ${d(combats * (cout.last as num))} \$, '
        '${h(vagues * 12)} à ${h(vagues * 25)}';
  }

  Future<void> _lancer() async {
    final combats = _combats;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Lancer le tournoi ?'),
        content: Text(
          '$combats combats sur Google Cloud : $_candidatsBuilds build(s) × $_candidatsProfils profil(s) contre '
          '${_adversaires.length} adversaire(s), sur $_graines graine(s). Coût et durée estimés : '
          '${_estimation(combats)}. Facturé sur le projet Google. Rien n\'est changé sur Leek Wars. Un seul '
          'tournoi ou une seule sonde à la fois ; les résultats arrivent au fil de l\'eau.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Lancer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _busy.value = true;
    _erreur.value = null;
    try {
      await callServer('runEngineProbe', {
        'mode': 'tournoi',
        'config': _config(),
      }, const Duration(minutes: 5));
      _onglet.value = 0;
    } on ServerException catch (e) {
      _erreur.value = e.texte;
    } finally {
      _busy.value = false;
    }
  }

  String _nomLibre(String base, List<Map<String, dynamic>> liste) {
    final pris = {for (final x in liste) '${x['nom']}'};
    if (!pris.contains(base)) return base;
    for (var i = 2; ; i++) {
      final n = '$base $i';
      if (!pris.contains(n)) return n.length > 24 ? '$i' : n;
    }
  }

  Future<void> _editerBuild(int? i) async {
    final depart = i == null
        ? (_copie(_builds.isEmpty ? const {} : _builds.first)
            ..['nom'] = _nomLibre('Build', _builds))
        : _copie(_builds[i]);
    final b = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _BuildDialog(depart, {
        for (var k = 0; k < _builds.length; k++)
          if (k != i) '${_builds[k]['nom']}',
      }),
    );
    if (b == null) return;
    _change(() => i == null ? _builds.add(b) : _builds[i] = b);
  }

  Future<void> _editerProfil(int? i, [Map? modele]) async {
    final depart = i == null
        ? (_copie(modele ?? (_profils.isEmpty ? const {} : _profils.first))
            ..['nom'] = _nomLibre('${modele?['nom'] ?? 'Profil'}', _profils))
        : _copie(_profils[i]);
    final p = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _ProfilDialog(
        depart,
        Map<String, dynamic>.from(_options?['niveaux'] as Map? ?? const {}),
        {
          for (var k = 0; k < _profils.length; k++)
            if (k != i) '${_profils[k]['nom']}',
        },
      ),
    );
    if (p == null) return;
    _change(() => i == null ? _profils.add(p) : _profils[i] = p);
  }

  /// Retire l'entrée `i` d'un axe (0 : builds, 1 : profils) et les adversaires qui la jouent ; décale les indices.
  void _retirer(int axe, int i) => _change(() {
    (axe == 0 ? _builds : _profils).removeAt(i);
    _adversaires = [
      for (final a in _adversaires)
        if (a[axe] != i)
          [
            axe == 0 && a[0] > i ? a[0] - 1 : a[0],
            axe == 1 && a[1] > i ? a[1] - 1 : a[1],
          ],
    ];
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Analyse de sensibilité', style: theme.textTheme.titleLarge),
        Text(
          'Quels builds et quels profils gagnent contre qui, sur le moteur officiel. Tout se règle ici.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        ValueListenableBuilder(
          valueListenable: _onglet,
          builder: (context, onglet, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(
                      value: 0,
                      icon: Icon(Icons.leaderboard_outlined),
                      label: Text('Résultats'),
                    ),
                    ButtonSegment(
                      value: 1,
                      icon: Icon(Icons.tune),
                      label: Text('Réglages et lancement'),
                    ),
                  ],
                  selected: {onglet},
                  onSelectionChanged: (v) => _onglet.value = v.first,
                ),
              ),
              const SizedBox(height: 12),
              if (onglet == 1) _carte(_ongletReglages(context)),
              if (onglet == 0) _ongletResultats(context),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  static Widget _carte(Widget child) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );

  Widget _ongletReglages(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ValueListenableBuilder(
          valueListenable: _chargement,
          builder: (context, etat, _) {
            if (etat == '') return const LinearProgressIndicator();
            if (etat != null) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    etat,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  TextButton(
                    onPressed: () {
                      _chargement.value = null;
                      _charger();
                    },
                    child: const Text('Réessayer'),
                  ),
                ],
              );
            }
            if (_options == null) return const SizedBox.shrink();
            return ValueListenableBuilder(
              valueListenable: _rev,
              builder: (context, _, _) => _reglages(context),
            );
          },
        ),
        ValueListenableBuilder(
          valueListenable: _erreur,
          builder: (_, e, _) => e == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SelectableText(
                    e,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _ongletResultats(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder(
      stream: _tournois,
      builder: (context, snap) {
        if (snap.hasError) {
          return Text(
            'Tournois illisibles : ${snap.error}',
            style: TextStyle(color: theme.colorScheme.error),
          );
        }
        if (snap.data == null) return const LinearProgressIndicator();
        final docs =
            snap.data!.docs.where((d) => d.data()['mode'] == 'tournoi').toList()
              ..sort((a, b) => _date(b.data()).compareTo(_date(a.data())));
        if (docs.isEmpty) {
          return _carte(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Aucun tournoi lancé pour l\'instant.'),
                TextButton(
                  onPressed: () => _onglet.value = 1,
                  child: const Text('Régler et lancer un tournoi'),
                ),
              ],
            ),
          );
        }
        return _resultats(context, [
          for (final d in docs) {...d.data(), 'id': d.id},
        ]);
      },
    );
  }

  /// État du dernier tournoi, choix des tournois à cumuler, puis tableaux : un jeu par version, ou un seul si groupées.
  Widget _resultats(
    BuildContext context,
    List<Map<String, dynamic>> docs,
  ) => ValueListenableBuilder(
    valueListenable: _rev,
    builder: (context, _, _) {
      final ids = {for (final d in docs) '${d['id']}'};
      _choisis.retainAll(ids);
      if (_choisis.isEmpty) _choisis.add('${docs.first['id']}');
      final reference = signatureTournoi(
        docs.firstWhere((d) => _choisis.contains('${d['id']}')),
      );
      final pris = [
        for (final d in docs)
          if (_choisis.contains('${d['id']}') &&
              signatureTournoi(d) == reference)
            d,
      ];
      final versions = <String, List<Map>>{};
      for (final d in pris) {
        (versions[versionTournoi(d)] ??= []).add(d);
      }
      final groupes = _grouper || versions.length < 2
          ? {versions.keys.join(' + '): pris}
          : versions;
      String combats(List<Map> l) =>
          '${l.fold<int>(0, (s, d) => s + _n((d['mesures'] as Map?)?['rendus']))} combats';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _carte(_ResultatTournoi(docs.first)),
          _carte(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Tournois pris en compte',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Text(
                  'Coche plusieurs tournois pour cumuler leurs combats. Seuls des tournois aux mêmes builds, profils '
                  'et adversaires se cumulent : en cocher un autre repart de lui.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final d in docs.take(12))
                      FilterChip(
                        selected: _choisis.contains('${d['id']}'),
                        label: Text(
                          '${jourHeure(_date(d))} · ${versionTournoi(d)} · ${combats([d])}'
                          '${signatureTournoi(d) == reference ? '' : ' · autres réglages'}',
                        ),
                        onSelected: (v) => _change(() {
                          final id = '${d['id']}';
                          if (signatureTournoi(d) != reference) {
                            _choisis = {id};
                          } else if (v) {
                            _choisis.add(id);
                          } else if (_choisis.length > 1) {
                            _choisis.remove(id);
                          }
                        }),
                      ),
                  ],
                ),
                if (versions.length > 1)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Grouper les versions de l\'IA'),
                    subtitle: const Text(
                      'Séparées : un jeu de tableaux par version, pour voir l\'effet d\'un changement d\'IA.',
                    ),
                    value: _grouper,
                    onChanged: (v) => _change(() => _grouper = v),
                  ),
              ],
            ),
          ),
          for (final g in groupes.entries)
            _carte(
              _ResultatTournoi(
                Map<String, dynamic>.from(g.value.first),
                cumul: cumulTournois(g.value),
                titre:
                    'Résultats ${g.key} · ${g.value.length} tournoi(s) · ${combats(g.value)}',
              ),
            ),
        ],
      );
    },
  );

  Widget _reglages(BuildContext context) {
    final theme = Theme.of(context);
    final max = _plafonds;
    final combats = _combats;
    final plafond = _n(max['combats'], 1000);
    final presets = [
      for (final p in (_options?['profils'] as List? ?? const []))
        if (p is Map) p,
    ];
    Widget titre(String t, String aide) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(t, style: theme.textTheme.titleSmall),
          Text(aide, style: theme.textTheme.bodySmall),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Chaque candidat (un build avec un profil) affronte chaque adversaire sur les mêmes graines : seuls le '
          'build et le profil changent. IA jouée : le livre au commit en ligne ${_options?['sha7'] ?? ''}.',
          style: theme.textTheme.bodySmall,
        ),
        titre(
          'Builds à tester',
          'Caractéristiques, armes et puces libres : le moteur ne vérifie ni la possession ni le niveau.',
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (var i = 0; i < _builds.length; i++)
              InputChip(
                label: Text(
                  '${_builds[i]['nom']}${_builds[i]['seul'] == true ? ' (adversaire)' : ''}',
                ),
                tooltip:
                    '${_resumeBuild(_builds[i])} · capital ${capitalBuild(_builds[i])}',
                onPressed: () => _editerBuild(i),
                onDeleted: _builds.length > 1 ? () => _retirer(0, i) : null,
              ),
            if (_builds.length < _n(max['builds'], 8))
              ActionChip(
                avatar: const Icon(Icons.add, size: 18),
                label: const Text('Build'),
                onPressed: () => _editerBuild(null),
              ),
          ],
        ),
        titre(
          'Profils à tester',
          'Neuf poids aux niveaux nommés du dépôt d\'IA ; les robots de test servent de modèles.',
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (var i = 0; i < _profils.length; i++)
              InputChip(
                label: Text(
                  '${_profils[i]['nom']}${_profils[i]['seul'] == true ? ' (adversaire)' : ''}',
                ),
                tooltip: [
                  for (final k in _poids.keys.take(7))
                    '${_poids[k]} ${(_profils[i]['poids'] as Map?)?[k]}',
                ].join(' · '),
                onPressed: () => _editerProfil(i),
                onDeleted: _profils.length > 1 ? () => _retirer(1, i) : null,
              ),
            if (_profils.length < _n(max['profils'], 10))
              PopupMenuButton<Map?>(
                tooltip: 'Ajouter un profil',
                onSelected: (m) => _editerProfil(null, m),
                itemBuilder: (_) => [
                  for (final p in presets)
                    PopupMenuItem(value: p, child: Text('Modèle ${p['nom']}')),
                ],
                child: const Chip(
                  avatar: Icon(Icons.add, size: 18),
                  label: Text('Profil'),
                ),
              ),
          ],
        ),
        titre(
          'Adversaires',
          'Chaque adversaire est un build et un profil de la liste ; tous les candidats le rencontrent.',
        ),
        for (var i = 0; i < _adversaires.length; i++)
          Row(
            children: [
              Expanded(
                child: DropdownButton<int>(
                  isExpanded: true,
                  value: _adversaires[i][0],
                  items: [
                    for (var b = 0; b < _builds.length; b++)
                      DropdownMenuItem(
                        value: b,
                        child: Text('${_builds[b]['nom']}'),
                      ),
                  ],
                  onChanged: (v) => _change(() => _adversaires[i][0] = v ?? 0),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButton<int>(
                  isExpanded: true,
                  value: _adversaires[i][1],
                  items: [
                    for (var p = 0; p < _profils.length; p++)
                      DropdownMenuItem(
                        value: p,
                        child: Text('${_profils[p]['nom']}'),
                      ),
                  ],
                  onChanged: (v) => _change(() => _adversaires[i][1] = v ?? 0),
                ),
              ),
              IconButton(
                tooltip: 'Retirer cet adversaire',
                icon: const Icon(Icons.close),
                onPressed: _adversaires.length > 1
                    ? () => _change(() => _adversaires.removeAt(i))
                    : null,
              ),
            ],
          ),
        if (_adversaires.length < _n(max['adversaires'], 8))
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Adversaire'),
              onPressed: () => _change(() {
                // Premier couple pas encore pris.
                for (var b = 0; b < _builds.length; b++) {
                  for (var p = 0; p < _profils.length; p++) {
                    if (!_adversaires.any((a) => a[0] == b && a[1] == p)) {
                      _adversaires.add([b, p]);
                      return;
                    }
                  }
                }
              }),
            ),
          ),
        titre(
          'Graines par duel',
          'Nombre de combats de chaque candidat contre chaque adversaire. Plus de graines : moins de hasard, plus cher.',
        ),
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.remove),
              onPressed: _graines > 1 ? () => _change(() => _graines--) : null,
            ),
            Text('$_graines', style: theme.textTheme.titleMedium),
            IconButton(
              icon: const Icon(Icons.add),
              onPressed: _graines < _n(max['graines'], 40)
                  ? () => _change(() => _graines++)
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '$_candidatsBuilds build(s) × $_candidatsProfils profil(s) × ${_adversaires.length} adversaire(s) × '
          '$_graines graine(s) = $combats combats · ${_estimation(combats)}'
          '${combats > plafond ? ' · au plus $plafond par tournoi' : ''}',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: combats > plafond ? LwColors.of(context).lossText : null,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            ValueListenableBuilder(
              valueListenable: _busy,
              builder: (_, busy, _) => FilledButton.icon(
                onPressed: busy || combats < 1 || combats > plafond
                    ? null
                    : _lancer,
                icon: const Icon(Icons.emoji_events_outlined),
                label: Text(
                  busy
                      ? 'Préparation…'
                      : 'Lancer le tournoi ($combats combats)',
                ),
              ),
            ),
            PopupMenuButton<Map>(
              tooltip: 'Remplacer les réglages par un jeu tout prêt',
              onSelected: _prendre,
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: _options?['defaut'] as Map? ?? const {},
                  child: const Text('Par défaut : 4 archétypes × 5 profils'),
                ),
                for (final r in (_options?['reglages'] as List? ?? const []))
                  if (r is Map && r['config'] is Map)
                    PopupMenuItem(
                      value: r['config'] as Map,
                      child: Text('${r['nom']} : ${r['detail']}'),
                    ),
              ],
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                child: Text('Réglages prêts ▾'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Champ de nom d'un build ou d'un profil : 1 à 24 caractères, unique dans sa liste.
String? _nomInvalide(String nom, Set<String> pris) {
  final n = nom.trim();
  if (n.isEmpty || n.length > 24) return 'Nom de 1 à 24 caractères';
  if (pris.contains(n)) return 'Nom déjà pris';
  return null;
}

class _BuildDialog extends StatefulWidget {
  const _BuildDialog(this.build, this.pris);
  final Map<String, dynamic> build;
  final Set<String> pris;

  @override
  State<_BuildDialog> createState() => _BuildDialogState();
}

class _BuildDialogState extends State<_BuildDialog> {
  late final Map<String, dynamic> b = widget.build;
  late final _nom = TextEditingController(text: '${b['nom'] ?? ''}');
  late final _champs = {
    for (final k in _caracs.keys) k: TextEditingController(text: '${_n(b[k])}'),
  };

  @override
  void dispose() {
    _nom.dispose();
    for (final c in _champs.values) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _objets(String kind, String cle, Map<String, dynamic> items) {
    final choisis = _ids(b[cle]);
    final dispo =
        items.entries
            .where(
              (e) =>
                  e.key.startsWith('${kind}_') &&
                  !choisis.contains(int.tryParse(e.key.split('_').last)),
            )
            .toList()
          ..sort(
            (x, y) =>
                _n((x.value as Map?)?['level'])
                    .compareTo(_n((y.value as Map?)?['level'])),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 2,
          children: [
            for (final id in choisis)
              InputChip(
                label: Text(itemLabel(items['${kind}_$id'] as Map?, id)),
                onDeleted: () => setState(
                  () => b[cle] = choisis.where((x) => x != id).toList(),
                ),
              ),
          ],
        ),
        DropdownButton<int>(
          isExpanded: true,
          value: null,
          hint: Text(
            kind == 'weapon' ? 'Ajouter une arme' : 'Ajouter une puce',
          ),
          items: [
            for (final e in dispo)
              DropdownMenuItem(
                value: int.tryParse(e.key.split('_').last) ?? 0,
                child: Text(
                  '${itemLabel(e.value as Map?, e.key)} (niv. ${_n((e.value as Map?)?['level'])})',
                ),
              ),
          ],
          onChanged: (v) {
            if (v != null && v > 0) setState(() => b[cle] = [...choisis, v]);
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    for (final e in _champs.entries) {
      b[e.key] = int.tryParse(e.value.text) ?? 0;
    }
    final erreur = _nomInvalide(_nom.text, widget.pris);
    final armes = _ids(b['weapons']).length;
    return AlertDialog(
      title: const Text('Build'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: ValueListenableBuilder(
            valueListenable: catalog,
            builder: (context, items, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: _nom,
                  maxLength: 24,
                  decoration: InputDecoration(
                    labelText: 'Nom',
                    errorText: erreur,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final e in _caracs.entries)
                      SizedBox(
                        width: 96,
                        child: TextField(
                          controller: _champs[e.key],
                          keyboardType: const TextInputType.numberWithOptions(
                            signed: true,
                          ),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                              RegExp(r'^-?\d*'),
                            ),
                            LengthLimitingTextInputFormatter(5),
                          ],
                          decoration: InputDecoration(
                            labelText: e.value,
                            isDense: true,
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Capital des caractéristiques (hors composants) : ${capitalBuild(b)}. Valeurs totales, '
                  'composants compris : à capital égal, la comparaison des builds est équitable.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Adversaire seulement (pas candidat)'),
                  value: b['seul'] == true,
                  onChanged: (v) => setState(
                    () => v == true ? b['seul'] = true : b.remove('seul'),
                  ),
                ),
                Text('Armes', style: Theme.of(context).textTheme.titleSmall),
                _objets('weapon', 'weapons', items),
                const SizedBox(height: 8),
                Text('Puces', style: Theme.of(context).textTheme.titleSmall),
                _objets('chip', 'chips', items),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: erreur != null || armes < 1
              ? null
              : () => Navigator.pop(context, b..['nom'] = _nom.text.trim()),
          child: const Text('Valider'),
        ),
      ],
    );
  }
}

class _ProfilDialog extends StatefulWidget {
  const _ProfilDialog(this.profil, this.niveaux, this.pris);
  final Map<String, dynamic> profil;
  final Map<String, dynamic> niveaux;
  final Set<String> pris;

  @override
  State<_ProfilDialog> createState() => _ProfilDialogState();
}

class _ProfilDialogState extends State<_ProfilDialog> {
  late final _nom = TextEditingController(
    text: '${widget.profil['nom'] ?? ''}',
  );
  late bool _seul = widget.profil['seul'] == true;
  late final Map<String, dynamic> _valeurs = {
    ...(widget.profil['poids'] as Map? ?? const {}).map(
      (k, v) => MapEntry('$k', v),
    ),
  };

  @override
  void dispose() {
    _nom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final erreur = _nomInvalide(_nom.text, widget.pris);
    List<String> niveaux(String k) => [
      for (final n in (widget.niveaux[k] as List? ?? const [])) '$n',
    ];
    final complet = _poids.keys.every((k) => niveaux(k).contains(_valeurs[k]));
    return AlertDialog(
      title: const Text('Profil'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _nom,
                maxLength: 24,
                decoration: InputDecoration(
                  labelText: 'Nom',
                  errorText: erreur,
                ),
                onChanged: (_) => setState(() {}),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Adversaire seulement (pas candidat)'),
                value: _seul,
                onChanged: (v) => setState(() => _seul = v == true),
              ),
              Text(
                'Niveaux du plus faible au plus fort, comme dans WeightLevels.ts.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              for (final e in _poids.entries)
                Row(
                  children: [
                    Expanded(flex: 3, child: Text(e.value)),
                    Expanded(
                      flex: 2,
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: niveaux(e.key).contains(_valeurs[e.key])
                            ? '${_valeurs[e.key]}'
                            : null,
                        items: [
                          for (final n in niveaux(e.key))
                            DropdownMenuItem(value: n, child: Text(n)),
                        ],
                        onChanged: (v) => setState(() => _valeurs[e.key] = v),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: erreur != null || !complet
              ? null
              : () => Navigator.pop(context, <String, dynamic>{
                  'nom': _nom.text.trim(),
                  if (_seul) 'seul': true,
                  'poids': {for (final k in _poids.keys) k: _valeurs[k]},
                }),
          child: const Text('Valider'),
        ),
      ],
    );
  }
}

/// Dernier tournoi : état, avancement, puis tableaux (provisoires tant qu'il tourne).
class _ResultatTournoi extends StatelessWidget {
  const _ResultatTournoi(this.s, {this.cumul, this.titre});
  final Map<String, dynamic> s;

  /// Tableaux seuls, d'après un cumul de tournois (`cumulTournois`) et sous ce titre ; sinon l'état du tournoi `s`.
  final Map? cumul;
  final String? titre;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final status = s['status'];
    final m = s['mesures'] as Map? ?? const {};
    final t = cumul ?? s['tournoi'] as Map? ?? const {};
    final entete = cumul == null;
    final c = s['config'] as Map? ?? const {};
    final d = (s['createdAt'] as Timestamp?)?.toDate();
    final enCours = status == 'preparation' || status == 'en_cours';
    final attendus = _n(m['attendus']), rendus = _n(m['rendus']);
    final builds = [
      for (final b in (c['builds'] as List? ?? const []))
        '${(b as Map?)?['nom']}',
    ];
    final profils = [
      for (final p in (c['profils'] as List? ?? const []))
        '${(p as Map?)?['nom']}',
    ];
    final adversaires = [
      for (final a in (c['adversaires'] as List? ?? const []))
        '${(a as Map?)?['build']} · ${a?['profil']}',
    ];
    String nom(List<String> l, Object? i) =>
        i is num && i >= 0 && i < l.length ? l[i.toInt()] : '?';
    List<Map> liste(String k) => [
      for (final x in (t[k] as List? ?? const []))
        if (x is Map) x,
    ]..sort((a, b) => _score(b).compareTo(_score(a)));
    final duree = (m['dureeCombatMs'] as Map?)?['mediane'];
    final miroirs = t['miroirs'] as Map? ?? const {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (titre != null) ...[
          Text(titre!, style: theme.textTheme.titleMedium),
        ],
        if (entete) ...[
          Text('Dernier tournoi', style: theme.textTheme.titleMedium),
          Text(
            [
              '${builds.length} build(s) × ${profils.length} profil(s) × ${adversaires.length} adversaire(s) × '
                  '${_n(c['graines'])} graine(s)',
              if (s['sha7'] != null) 'commit ${s['sha7']}',
              if (d != null) 'lancé le ${jourHeure(d)}',
            ].join(' · '),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          Text(
            switch (status) {
              'preparation' => 'Préparation (lecture du dépôt d\'IA)…',
              'en_cours' =>
                'En cours sur Cloud Run : $rendus combats rendus sur $attendus, tableaux provisoires.',
              'terminee' => 'Terminé : $rendus combats rendus sur $attendus.',
              'echec' => 'En échec.',
              _ => 'État inconnu ($status).',
            },
            style: TextStyle(
              color: status == 'echec'
                  ? lw.lossText
                  : enCours
                  ? lw.gold
                  : lw.winText,
            ),
          ),
          if (enCours) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: attendus > 0 && status == 'en_cours'
                  ? rendus / attendus
                  : null,
            ),
          ],
          if (s['error'] != null) ...[
            const SizedBox(height: 4),
            SelectableText(
              '${s['error']}',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
        ],
        if (entete && rendus > 0)
          Text(
            [
              if (duree is num) 'combat médian ${(duree / 1000).round()} s',
              '${_n(m['vcpuSecondes'])} vCPU-s',
              if (m['memoireMaxMo'] is num)
                'mémoire max ${m['memoireMaxMo']} Mo',
              if (_n(m['nonJoues']) > 0)
                '${m['nonJoues']} combat(s) non joué(s)',
              if (_n(m['echecsMoteur']) > 0)
                '${m['echecsMoteur']} échec(s) du moteur',
              if (_n(m['coupuresHorloge']) > 0)
                '${m['coupuresHorloge']} coupure(s) à l\'horloge',
              if (_n(miroirs['r']) > 0)
                'duels identiques (bruit) : ${_bilan(miroirs)}',
            ].join(' · '),
            style: theme.textTheme.bodySmall,
          ),
        if (!entete) ...[
          Text(
            'Score : victoire 1, nul ½, en % des combats rendus. Marge : part de PV restants du candidat moins '
            'celle de l\'adversaire, médiane en points.',
            style: theme.textTheme.bodySmall,
          ),
          _tableau(
            context,
            'Classement des candidats',
            const ['Build · profil', 'V · D · N', 'Score', 'Marge', 'Tours'],
            [
              for (final x in liste('candidats'))
                [
                  '${nom(builds, x['b'])} · ${nom(profils, x['p'])}',
                  _bilan(x),
                  _pct(x),
                  _marge(x),
                  _tours(x),
                ],
            ],
          ),
          _tableau(
            context,
            'Par build (tous profils)',
            const ['Build', 'V · D · N', 'Score', 'Marge', 'Tours'],
            [
              for (final x in liste('builds'))
                [nom(builds, x['b']), _bilan(x), _pct(x), _marge(x), _tours(x)],
            ],
          ),
          _tableau(
            context,
            'Par profil (tous builds)',
            const ['Profil', 'V · D · N', 'Score', 'Marge', 'Tours'],
            [
              for (final x in liste('profils'))
                [
                  nom(profils, x['p']),
                  _bilan(x),
                  _pct(x),
                  _marge(x),
                  _tours(x),
                ],
            ],
          ),
          _matrice(
            context,
            'Build contre adversaire (score des candidats, %)',
            builds,
            adversaires,
            t['buildAdversaire'],
            'b',
          ),
          _matrice(
            context,
            'Profil contre adversaire (score des candidats, %)',
            profils,
            adversaires,
            t['profilAdversaire'],
            'p',
          ),
        ],
      ],
    );
  }

  static num _score(Map x) => x['score'] is num ? x['score'] as num : -1;
  static String _bilan(Map x) =>
      '${_n(x['v'])} · ${_n(x['d'])} · ${_n(x['n'])}';
  static String _pct(Map x) =>
      x['score'] is num ? '${(x['score'] as num).toStringAsFixed(0)} %' : '—';
  static String _marge(Map x) {
    final v = x['marge'];
    return v is num
        ? '${v > 0 ? '+' : ''}${v.toStringAsFixed(1).replaceAll('.', ',')}'
        : '—';
  }

  static String _tours(Map x) =>
      x['tours'] is num ? '${(x['tours'] as num).round()}' : '—';

  /// Couleur d'un score : vert au-dessus de 60 %, rouge sous 40 %.
  static Color? _couleur(BuildContext context, String cellule) {
    final v = cellule.endsWith('%')
        ? num.tryParse(cellule.replaceAll('%', '').trim())
        : null;
    if (v == null) return null;
    final lw = LwColors.of(context);
    return v >= 60
        ? lw.winText
        : v <= 40
        ? lw.lossText
        : null;
  }

  static Widget _tableau(
    BuildContext context,
    String titre,
    List<String> colonnes,
    List<List<String>> lignes,
  ) => lignes.isEmpty
      ? const SizedBox.shrink()
      : Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 12),
            Text(titre, style: Theme.of(context).textTheme.titleSmall),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columnSpacing: 20,
                headingRowHeight: 32,
                dataRowMinHeight: 28,
                dataRowMaxHeight: 32,
                columns: [for (final c in colonnes) DataColumn(label: Text(c))],
                rows: [
                  for (final l in lignes)
                    DataRow(
                      cells: [
                        for (final v in l)
                          DataCell(
                            Text(
                              v,
                              style: TextStyle(
                                color: _couleur(context, v),
                                fontWeight: v.endsWith('%')
                                    ? FontWeight.w600
                                    : null,
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ],
        );

  /// Tableau croisé : une ligne par entrée de `lignes` (axe `axe`), une colonne par adversaire, score en %.
  static Widget _matrice(
    BuildContext context,
    String titre,
    List<String> lignes,
    List<String> adversaires,
    Object? cellules,
    String axe,
  ) {
    final scores = <String, String>{
      for (final x in (cellules as List? ?? const []))
        if (x is Map) '${x[axe]}|${x['a']}': _pct(x),
    };
    if (scores.isEmpty) return const SizedBox.shrink();
    return _tableau(
      context,
      titre,
      ['', for (final a in adversaires) 'contre $a'],
      [
        for (var i = 0; i < lignes.length; i++)
          [
            lignes[i],
            for (var a = 0; a < adversaires.length; a++) scores['$i|$a'] ?? '—',
          ],
      ],
    );
  }
}
