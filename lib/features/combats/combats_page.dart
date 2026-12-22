import '../../core/icones.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/avatar.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import 'fight_tile.dart';
import 'indicateurs.dart';
import 'tournoi_moteur.dart';
import 'tournois_ia.dart';
import 'test_series_page.dart';
import 'test_sheet.dart';
import 'versions_page.dart';
import '../equipe/poireau_page.dart';
import '../reglages/menu_compte.dart';
import '../reglages/synchro.dart';

/// Lancer des combats solo, fermier ou d'équipe et voir leurs résultats (sans rejeu). Mode Test : séries gratuites,
/// hors classement, contre les robots de Leek Wars.
class CombatsPage extends StatefulWidget {
  const CombatsPage({super.key});

  @override
  State<CombatsPage> createState() => _CombatsPageState();
}

class _CombatsPageState extends State<CombatsPage> {
  final _busy = ValueNotifier<bool>(false);

  /// Mode « Test » (combats contre les robots) plutôt que « Classés ».
  final _test = ValueNotifier<bool>(false);

  /// Onglet « Sensibilité » : combats joués par le moteur officiel (sonde, puis campagnes ; ADR-005).
  bool _sensibilite = false;

  /// Onglet « Tournois » : nos combats du tournoi d'IA de Leek Wars, gardés dans HQ (`tournois_ia.dart`).
  bool _tournois = false;

  /// farmerId -> potager (combats restants, fermier/équipe possibles, compositions) ou {'error': …}.
  final _garden = ValueNotifier<Map<int, Map>>({});
  Timer? _timer;

  /// Incrémenté par « Réessayer » : recrée les flux Firestore après une erreur.
  int _essai = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
    synchro.addListener(_apresSynchro);
  }

  int _synchroVue = synchro.passages;

  /// Après une synchro (bouton de la barre) : combats restants et compositions relus pour chaque compte affiché (un
  /// achat de combats fait sur le site apparaît), et suivi des combats encore en cours repris.
  Future<void> _apresSynchro() async {
    if (!mounted || synchro.passages == _synchroVue) return;
    _synchroVue = synchro.passages;
    // Un compte après l'autre : des lectures simultanées font refuser des requêtes par Leek Wars (`rate_limit`).
    for (final f in _garden.value.keys.toList()) {
      await _loadRemaining(f);
    }
    if (mounted && synchro.enAttente > 0) _refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    synchro.removeListener(_apresSynchro);
    super.dispose();
  }

  void _snack(String m) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    }
  }

  /// Appel d'actualisation en cours (un seul à la fois), passages faits et échecs de suite.
  bool _enCours = false;
  int _passages = 0;
  int _echecs = 0;

  /// Met à jour les combats en attente ; recommence toutes les 5 s tant qu'il en reste (10 min au plus), et après une
  /// erreur passagère avec un délai qui double (5 essais au plus). Le serveur relève aussi les combats toutes les 10 min.
  Future<void> _refresh({bool nouveau = true}) async {
    if (_enCours) return;
    if (nouveau) {
      _passages = 0;
      _echecs = 0;
    }
    _timer?.cancel();
    _enCours = true;
    try {
      final r = await callServer('refreshFights') as Map;
      _echecs = 0;
      if ((r['pending'] as int? ?? 0) > 0 && mounted && ++_passages < 120) {
        _timer = Timer(
          const Duration(seconds: 5),
          () => _refresh(nouveau: false),
        );
      }
    } catch (e) {
      final passager =
          e is! ServerException ||
          RegExp(r'\[(deadline-exceeded|unavailable|internal)\]$')
              .hasMatch(e.message);
      if (passager && ++_echecs <= 5 && mounted) {
        debugPrint('Actualisation des combats, nouvel essai : $e');
        _timer = Timer(
          Duration(seconds: 5 << _echecs),
          () => _refresh(nouveau: false),
        );
      } else {
        _snack('Actualisation des combats : $e');
      }
    } finally {
      _enCours = false;
    }
  }

  Future<void> _loadRemaining(int farmerId) async {
    try {
      final g = await callServer('gardenStatus', {'farmerId': farmerId}) as Map;
      _garden.value = {..._garden.value, farmerId: g};
    } on ServerException catch (e) {
      _garden.value = {
        ..._garden.value,
        farmerId: {'error': 'combats restants inconnus : $e'},
      };
    }
  }

  /// Bouton d'une cible : « Combattre » (classés) ou « Tester » (feuille des combats de test).
  Widget _bouton(
    bool busy,
    bool test,
    Map<String, dynamic> target,
    String label,
    int farmerId,
    Object? remaining,
  ) => FilledButton.tonal(
    onPressed: busy
        ? null
        : test
        ? () => ouvrirTest(context, target: target, label: label)
        : () => _launch(target, label, farmerId, remaining),
    child: Text(test ? 'Tester' : 'Combattre'),
  );

  /// Délai accordé à `startFights` : un lot de 50 combats prend quelques minutes (la Function a 300 s).
  static const _delaiLot = Duration(seconds: 310);

  /// `target` : {'kind': 'solo', 'leekId'} | {'kind': 'farmer', 'farmerId'} | {'kind': 'team', 'farmerId', 'compositionId'}.
  /// `remaining` : combats restants du compte (solo, fermier) ou de la composition (équipe), si connus.
  Future<void> _launch(
    Map<String, dynamic> target,
    String label,
    int farmerId,
    Object? remaining,
  ) async {
    final choice = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => _OpponentSheet(target: target, remaining: remaining),
    );
    if (choice == null || !mounted) return;
    final count = choice['count'] as int? ?? 1;
    if (count > 1) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Lancer $count combats ?'),
          content: Text(
            '$count combats pour $label, contre des adversaires tirés au hasard. '
            '${remaining is int ? 'Il en reste $remaining ; il en restera ${(remaining - count).clamp(0, remaining)}.' : 'Combats restants inconnus.'} '
            'Le lancement s\'arrête au premier refus de Leek Wars.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text('Lancer $count combats'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    _busy.value = true;
    try {
      final data = {...target, ...choice};
      final r = await callServer('startFights', data, _delaiLot) as Map;
      final n = (r['started'] as List).length;
      _snack(
        '$n combat(s) lancé(s) pour $label${r['stoppedBy'] == null ? '' : ' — arrêt : ${r['stoppedBy']}'}',
      );
      await _loadRemaining(farmerId);
      await Future<void>.delayed(const Duration(seconds: 3));
      await _refresh();
    } on ServerException catch (e) {
      _snack('Lancement : $e');
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Combats'),
        actions: [
          IconButton(
            tooltip: 'Évolution des versions',
            icon: const Icon(HqIcons.evolutionVersions),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const VersionsPage()),
            ),
          ),
          const MenuCompte(),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(4),
          child: ValueListenableBuilder(
            valueListenable: _busy,
            builder: (_, b, _) =>
                b ? const LinearProgressIndicator() : const SizedBox(height: 4),
          ),
        ),
      ),
      body: StreamBuilder(
        key: ValueKey(_essai),
        stream: mine('leeks').snapshots(),
        builder: (context, leekSnap) {
          if (leekSnap.hasError) {
            return EtatErreur(
              'Lecture des poireaux impossible.',
              detail: leekSnap.error,
              onRetry: () => setState(() => _essai++),
            );
          }
          if (!leekSnap.hasData) {
            return const EtatChargement(message: 'Chargement des poireaux…');
          }
          // Du plus haut niveau au plus petit (le regroupement par compte se fait ensuite).
          final leeks = leekSnap.data!.docs.map((d) => d.data()).toList()
            ..sort(
              (a, b) => ((b['level'] as int?) ?? 0).compareTo(
                (a['level'] as int?) ?? 0,
              ),
            );
          if (leeks.isEmpty) {
            return const EtatVide(
              'Aucun poireau : ajoute un compte et lance une synchro depuis l\'onglet Équipe.',
            );
          }
          final farmers = {
            for (final l in leeks)
              l['farmerId'] as int: l['farmerName'] as String,
          };
          // Charge les combats restants des comptes pas encore vus, après la construction (pas de notification pendant build).
          final missing = farmers.keys
              .where((f) => !_garden.value.containsKey(f))
              .toList();
          if (missing.isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              for (final f in missing) {
                if (_garden.value.containsKey(f)) continue;
                _garden.value = {..._garden.value, f: {}};
                _loadRemaining(f);
              }
            });
          }
          return ValueListenableBuilder(
            valueListenable: _test,
            builder: (context, test, _) => ListView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: largeurLectureMax,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          // Quatre onglets : sans coche et défilables, aucun libellé ne se coupe sur téléphone.
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SegmentedButton<int>(
                              showSelectedIcon: false,
                              segments: const [
                                ButtonSegment(value: 0, label: Text('Classés')),
                                ButtonSegment(value: 1, label: Text('Test')),
                                ButtonSegment(
                                  value: 3,
                                  label: Text('Tournois'),
                                ),
                                ButtonSegment(
                                  value: 2,
                                  label: Text('Sensibilité'),
                                ),
                              ],
                              selected: {
                                _tournois
                                    ? 3
                                    : (_sensibilite ? 2 : (test ? 1 : 0)),
                              },
                              onSelectionChanged: (v) {
                                setState(() {
                                  _sensibilite = v.first == 2;
                                  _tournois = v.first == 3;
                                });
                                if (v.first < 2) _test.value = v.first == 1;
                              },
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (_sensibilite) const TournoiMoteur(),
                        if (_tournois) const TournoisIa(),
                        if (!_sensibilite && !_tournois)
                          for (final f in farmers.entries)
                            _compte(
                              f.key,
                              f.value,
                              leeks
                                  .where((l) => l['farmerId'] == f.key)
                                  .toList(),
                              test,
                            ),
                        const SizedBox(height: 12),
                        if (_sensibilite || _tournois)
                          const SizedBox.shrink()
                        else if (test)
                          _seriesRecentes()
                        else ...[
                          Text(
                            'Derniers combats lancés depuis l\'app',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 8),
                          StreamBuilder(
                            key: ValueKey(_essai),
                            stream: mine('fights')
                                .where('source', isEqualTo: 'app')
                                .orderBy('launchedAt', descending: true)
                                .limit(50)
                                .snapshots(),
                            builder: (context, snap) {
                              if (snap.hasError) {
                                return EtatErreur(
                                  'Lecture des combats impossible.',
                                  detail: snap.error,
                                  onRetry: () => setState(() => _essai++),
                                );
                              }
                              if (!snap.hasData) return const EtatChargement();
                              final fights = snap.data!.docs;
                              if (fights.isEmpty) {
                                return const EtatVide(
                                  'Aucun combat lancé depuis l\'app pour l\'instant.',
                                );
                              }
                              return Column(
                                children: [
                                  for (final f in fights) FightTile(f.data()),
                                ],
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// « Dernières séries de test » : les 10 dernières séries, une ligne chacune, qui ouvre la page de la série.
  Widget _seriesRecentes() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'Dernières séries de test',
        style: Theme.of(context).textTheme.titleMedium
            ?.copyWith(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 8),
      StreamBuilder(
        key: ValueKey(_essai),
        stream: mine('testSeries')
            .orderBy('createdAt', descending: true)
            .limit(10)
            .snapshots(),
        builder: (context, snap) {
          if (snap.hasError) {
            return EtatErreur(
              'Lecture des séries de test impossible.',
              detail: snap.error,
              onRetry: () => setState(() => _essai++),
            );
          }
          if (!snap.hasData) return const EtatChargement();
          final series = snap.data!.docs;
          if (series.isEmpty) {
            return const EtatVide(
              'Aucune série de test : appuie sur « Tester » à côté d\'un poireau.',
            );
          }
          return Card(
            child: Column(
              children: [
                for (final d in series)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      serieEnCours(d.data())
                          ? Icons.hourglass_top
                          : Icons.science_outlined,
                    ),
                    title: Text(resumeSerie(d.data())),
                    subtitle: coupuresSerieTexte(
                      context,
                      d.data(),
                      compact: true,
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => TestSeriesPage(id: d.id),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ],
  );

  /// Bloc d'un compte : combats restants (ou « Gratuit » en mode Test), poireaux (solo), combat de fermier et compositions d'équipe.
  Widget _compte(
    int farmerId,
    String name,
    List<Map<String, dynamic>> leeks,
    bool test,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: ValueListenableBuilder(
        valueListenable: _garden,
        builder: (context, gardens, _) {
          final g = gardens[farmerId] ?? {};
          final comps = (g['compositions'] as List?) ?? [];
          final remaining = g['fights'];
          return ValueListenableBuilder(
            valueListenable: _busy,
            builder: (context, busy, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  color: scheme.surfaceContainerHigh,
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      ),
                      if (g['error'] != null)
                        Flexible(
                          child: Text(
                            '${g['error']}',
                            textAlign: TextAlign.end,
                            style: TextStyle(color: scheme.error),
                          ),
                        )
                      else if (test)
                        Pastille(
                          'Gratuit, hors classement',
                          color: LwColors.of(context).greenText,
                        )
                      else if (remaining == null)
                        Text(
                          'Combats restants…',
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        )
                      else
                        Pastille(
                          '$remaining combat${remaining == 1 ? '' : 's'} restant${remaining == 1 ? '' : 's'}'
                          '${g['maxFights'] == null ? '' : ' / ${g['maxFights']}'}',
                          color: remaining == 0
                              ? scheme.error
                              : LwColors.of(context).greenText,
                        ),
                    ],
                  ),
                ),
                for (final l in leeks)
                  _ligneEtroite(
                    context,
                    actions: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!test)
                          AnalyseBouton(
                            leekId: l['id'] as int,
                            leekName: l['name'] as String,
                            compact: true,
                          ),
                        _bouton(
                          busy,
                          test,
                          {'kind': 'solo', 'leekId': l['id']},
                          l['name'] as String,
                          farmerId,
                          remaining,
                        ),
                      ],
                    ),
                    tile: (actions) => ListTile(
                      dense: true,
                      // Un appui ouvre la fiche du poireau (profil, caractéristiques, équipement).
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => PoireauPage(leekId: l['id'] as int),
                        ),
                      ),
                      leading: LeekAvatar(
                        level: l['level'] as int?,
                        skin: l['skin'],
                        size: 32,
                      ),
                      title: Text(
                        '${l['name']}',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Wrap(
                        spacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text('Niv. ${l['level']}'),
                          TalentPastille(l['talent']),
                          if ((l['capital'] as num? ?? 0) > 0)
                            CapitalPastille(l['capital']),
                          _EquipementMini(leek: l),
                        ],
                      ),
                      trailing: actions,
                    ),
                  ),
                // Combats fermier (tous les poireaux du compte) et d'équipe (par composition), séparés des
                // combats de poireau par un trait et un intitulé, dans le même cadre.
                if (g['farmerEnabled'] == true ||
                    g['teamEnabled'] == true ||
                    comps.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Row(
                      children: [
                        Text(
                          'Fermier et équipe',
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: Divider(color: scheme.outline)),
                      ],
                    ),
                  ),
                if (g['farmerEnabled'] == true)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.groups_2_outlined),
                    title: const Text('Combat de fermier (tous les poireaux)'),
                    trailing: _bouton(
                      busy,
                      test,
                      {'kind': 'farmer', 'farmerId': farmerId},
                      '$name (fermier)',
                      farmerId,
                      remaining,
                    ),
                  ),
                for (final c in comps)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.shield_outlined),
                    title: Text('Équipe · ${c['name']}'),
                    subtitle: Text(
                      [
                        (c['leeks'] as List).join(', '),
                        if (c['fights'] != null) '${c['fights']} combats',
                      ].where((x) => x.isNotEmpty).join(' · '),
                    ),
                    trailing: _bouton(
                      busy,
                      test,
                      {
                        'kind': 'team',
                        'farmerId': farmerId,
                        'compositionId': c['id'],
                      },
                      '${c['name']} (équipe)',
                      farmerId,
                      c['fights'],
                    ),
                  ),
                if (g['teamEnabled'] == true && comps.isEmpty)
                  const ListTile(
                    dense: true,
                    leading: Icon(Icons.shield_outlined),
                    title: Text(
                      'Combats d\'équipe : aucune composition trouvée sur ce compte.',
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Choix de l'adversaire : un adversaire proposé, ou N combats contre des adversaires tirés au hasard.
class _OpponentSheet extends StatefulWidget {
  const _OpponentSheet({required this.target, required this.remaining});
  final Map<String, dynamic> target;
  final Object? remaining;

  @override
  State<_OpponentSheet> createState() => _OpponentSheetState();
}

class _OpponentSheetState extends State<_OpponentSheet> {
  late Future<dynamic> _opponents = callServer('fightOpponents', widget.target);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _opponents,
      builder: (context, snap) {
        if (snap.hasError) {
          return EtatErreur(
            'Adversaires indisponibles.',
            detail: snap.error,
            onRetry: () => setState(
              () => _opponents = callServer('fightOpponents', widget.target),
            ),
          );
        }
        if (!snap.hasData) {
          return const EtatChargement(message: 'Recherche d\'adversaires…');
        }
        final list = snap.data as List;
        final remaining = widget.remaining;
        return ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                remaining is int
                    ? 'Chaque combat utilise 1 des $remaining combats restants.'
                    : 'Chaque combat utilise 1 combat du compte (combats restants inconnus).',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  // Pas assez de combats pour 5, 10, 25 ou 50 : le bouton lance ceux qui restent (« 4 au hasard »), sans doublon.
                  for (final n in {
                    for (final n in [1, 5, 10, 25, 50])
                      remaining is int && remaining > 0 && n > remaining
                          ? remaining
                          : n,
                  })
                    ActionChip(
                      label: Text('$n au hasard'),
                      onPressed: remaining is int && n > remaining
                          ? null
                          : () => Navigator.pop(context, {'count': n}),
                    ),
                ],
              ),
            ),
            for (final o in list)
              ListTile(
                title: Text('${o['name']}'),
                subtitle: Text(
                  [
                    if (o['level'] != null) 'Niveau ${o['level']}',
                    'talent ${o['talent']}',
                    if (o['leekCount'] != null) '${o['leekCount']} poireaux',
                  ].join(' · '),
                ),
                onTap: () => Navigator.pop(context, {'targetId': o['id']}),
              ),
          ],
        );
      },
    );
  }
}

/// Armes puis puces portées par un poireau, en vignettes de 22 px (nom en info-bulle).
class _EquipementMini extends StatelessWidget {
  const _EquipementMini({required this.leek});
  final Map leek;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: catalog,
    builder: (context, cat, _) => Wrap(
      spacing: 2,
      children: [
        for (final kind in ['weapon', 'chip'])
          for (final it
              in (leek[kind == 'weapon' ? 'weapons' : 'chips'] as List?) ??
                  const [])
            Builder(
              builder: (_) {
                final info = cat['${kind}_${(it as Map)['template']}'] as Map?;
                return Tooltip(
                  message: itemLabel(info, it['template']),
                  child: ItemImage(
                    kind: kind,
                    name: info?['name'] as String? ?? '#${it['template']}',
                    size: 22,
                  ),
                );
              },
            ),
      ],
    ),
  );
}

/// Ligne de poireau : boutons à droite sur grand écran, sous la ligne sur téléphone, pour laisser au nom et aux
/// pastilles toute la largeur.
Widget _ligneEtroite(
  BuildContext context, {
  required Widget actions,
  required Widget Function(Widget? actions) tile,
}) {
  if (MediaQuery.sizeOf(context).width >= 600) return tile(actions);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      tile(null),
      Padding(
        padding: const EdgeInsets.only(right: 16, bottom: 4),
        child: Align(alignment: Alignment.centerRight, child: actions),
      ),
    ],
  );
}
