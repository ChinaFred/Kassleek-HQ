import '../../core/icones.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/avatar.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../combats/analyse_combat_page.dart';
import '../combats/fight_tile.dart';
import '../combats/indicateurs.dart';
import '../combats/test_series_page.dart';
import '../combats/test_sheet.dart';
import '../combats/versions_page.dart';
import '../optimisation/recommandations_poireau.dart';
import 'caracteristiques.dart';
import 'ia_jouee.dart';
import 'item_detail.dart';
import 'reglages_ia.dart';
import '../reglages/menu_compte.dart';

/// Fiche d'un poireau : caractéristiques et équipement, modifiable depuis l'inventaire du compte.
class PoireauPage extends StatefulWidget {
  const PoireauPage({super.key, required this.leekId, this.capitalPrepare});
  final int leekId;

  /// Répartition du capital conseillée (gain par caractéristique), préremplie dans les caractéristiques et
  /// laissée à valider ; null : rien de prérempli.
  final Map<String, int>? capitalPrepare;

  @override
  State<PoireauPage> createState() => _PoireauPageState();
}

class _PoireauPageState extends State<PoireauPage> {
  final _busy = ValueNotifier<bool>(false);

  /// Incrémenté par « Réessayer » : recrée les flux Firestore après une erreur.
  int _essai = 0;

  @override
  void initState() {
    super.initState();
    // Relit le compte du poireau s'il n'a pas été lu depuis 5 min (changement fait sur le site de Leek Wars) ;
    // la fiche se met à jour d'elle-même par Firestore.
    callServer('syncIfStale', {'leekId': widget.leekId}).catchError((Object e) {
      debugPrint('Relecture du compte impossible : $e');
      return null;
    });
  }

  void _snack(SnackBar bar) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(bar);
  }

  /// Équipe ou retire un objet ; rend `true` si le serveur a accepté.
  Future<bool> _equip(String kind, String op, int itemId) async {
    _busy.value = true;
    try {
      await callServer('equip', {
        'leekId': widget.leekId,
        'kind': kind,
        'op': op,
        'itemId': itemId,
      });
      return true;
    } on ServerException catch (e) {
      _snack(SnackBar(content: Text('Équipement : $e')));
      return false;
    } finally {
      _busy.value = false;
    }
  }

  /// Retire un objet, puis propose de le ré-équiper : le retrait resynchronise le compte, l'objet revient dans
  /// une pile de l'inventaire de même modèle, que « Annuler » équipe à nouveau.
  Future<bool> _remove(
    String kind,
    Map<String, dynamic> item,
    String name,
    int farmerId,
  ) async {
    if (!await _equip(kind, 'remove', item['id'] as int)) return false;
    _snack(
      SnackBar(
        content: Text('Retiré : $name'),
        // Avec un bouton, Flutter garde le message affiché ; on le fait disparaître après 6 s.
        persist: false,
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: 'Annuler',
          onPressed: () => _undoRemove(kind, item['template'], name, farmerId),
        ),
      ),
    );
    return true;
  }

  /// Remplacer un objet : choix du nouvel objet d'abord (fermer le choix ne retire rien), puis échange par
  /// `equipTarget` (ajout puis retrait côté serveur quand les emplacements sont pleins).
  Future<void> _replace(
    String kind,
    Map<String, dynamic> item,
    String name,
    Map<String, dynamic> leek,
    Map<String, dynamic>? account,
    Map<String, dynamic> cat, {
    required bool chargement,
  }) => _pick(
    kind,
    leek,
    account,
    cat,
    chargement: chargement,
    remplace: (item, name),
  );

  /// Équipe le modèle `template` à la place de l'objet porté `old`. Avec une place libre, le serveur ajoute sans
  /// retirer : l'ancien objet est alors retiré ensuite, jamais avant.
  Future<void> _echanger(
    String kind,
    int template,
    Map<String, dynamic> old,
    String oldName,
  ) async {
    _busy.value = true;
    try {
      final r =
          (await callServer('equipTarget', {
            'leekId': widget.leekId,
            'kind': kind,
            'item': template,
            'replaces': old['template'] as int,
          }) as Map?) ??
          const {};
      final y = r['equipped'] as String? ?? '#$template';
      if (r['removed'] == null && r['alreadyEquipped'] != true) {
        try {
          await callServer('equip', {
            'leekId': widget.leekId,
            'kind': kind,
            'op': 'remove',
            'itemId': old['id'],
          });
        } on ServerException catch (e) {
          _snack(
            SnackBar(
              content: Text(
                '$y équipé, mais $oldName n\'a pas pu être retiré : ${e.texte}',
              ),
            ),
          );
          return;
        }
      }
      _snack(SnackBar(content: Text('$y équipé à la place de $oldName.')));
    } on ServerException catch (e) {
      _snack(SnackBar(content: Text('Remplacement : ${e.texte}')));
    } finally {
      _busy.value = false;
    }
  }

  Future<void> _undoRemove(
    String kind,
    Object? template,
    String name,
    int farmerId,
  ) async {
    final account =
        (await FirebaseFirestore.instance.doc('accounts/$farmerId').get())
            .data();
    final inv =
        (account?['inventory']?[kind == 'weapon' ? 'weapons' : 'chips']
            as List?) ??
        const [];
    final pile = inv.cast<Map>().where((p) => p['template'] == template);
    if (pile.isEmpty) {
      _snack(
        SnackBar(
          content: Text(
            '$name introuvable dans l\'inventaire : lance une synchro puis équipe-le.',
          ),
        ),
      );
      return;
    }
    if (await _equip(kind, 'add', pile.first['id'] as int)) {
      _snack(SnackBar(content: Text('Ré-équipé : $name')));
    }
  }

  /// Choix « Acheter… » de la liste d'équipement : ouvre le marché (`_marche`).
  static const _market = -1;

  /// Marché (J10) : armes ou puces achetables en habs, au niveau du poireau, de la plus haute à la plus basse.
  /// Un objet ouvre sa fiche, qui porte le bouton « Acheter ». Prix recopiés du marché par la synchro.
  Future<void> _marche(
    String kind,
    Map<String, dynamic> leek,
    Map<String, dynamic>? account,
    Map<String, dynamic> cat, {
    int? replaces,
  }) async {
    final level = leek['level'] as int;
    final habs = (account?['habs'] as num?)?.toInt();
    final items = [
      for (final e in cat.entries)
        if (e.key.startsWith('${kind}_') &&
            e.value is Map &&
            (e.value as Map)['buyable'] == true &&
            (e.value as Map)['price'] is num &&
            ((e.value as Map)['level'] as int? ?? 999) <= level)
          (int.parse(e.key.substring(kind.length + 1)), e.value as Map),
    ]..sort((a, b) => (b.$2['level'] as int).compareTo(a.$2['level'] as int));
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        builder: (ctx, scroll) => ListView(
          controller: scroll,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                items.isEmpty
                    ? 'Prix du marché inconnus : lance une synchro du compte.'
                    : '${kind == 'weapon' ? 'Armes' : 'Puces'} au niveau ${leek['name']} (niv. $level)'
                          '${habs == null ? '' : ' · $habs habs sur le compte'}',
                style: Theme.of(ctx).textTheme.titleSmall,
              ),
            ),
            for (final (id, info) in items)
              ListTile(
                leading: ItemImage(
                  kind: kind,
                  name: info['name'] as String,
                  size: 40,
                ),
                title: Text(itemLabel(info, id)),
                subtitle: Text('Niveau ${info['level']}'),
                trailing: Text(
                  '${info['price']} habs',
                  style: TextStyle(
                    color: habs != null && habs < (info['price'] as num)
                        ? Theme.of(ctx).colorScheme.error
                        : null,
                  ),
                ),
                // Après l'achat, la fiche propose d'équiper ce poireau (à la place de l'objet à remplacer).
                onTap: () => showItemDetail(
                  ctx,
                  kind: kind,
                  template: id,
                  stats: (leek['stats'] as Map?) ?? const {},
                  farmerId: leek['farmerId'] as int?,
                  leekId: widget.leekId,
                  replaces: replaces,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _pick(
    String kind,
    Map<String, dynamic> leek,
    Map<String, dynamic>? account,
    Map<String, dynamic> cat, {
    required bool chargement,
    (Map<String, dynamic>, String)? remplace,
  }) async {
    final list = kind == 'weapon' ? 'weapons' : 'chips';
    // Modèles déjà portés : un remplacement par l'un d'eux ne changerait rien.
    final portes = {
      for (final x in (leek[list] as List? ?? const []))
        if (x is Map) x['template'],
    };
    final inv = List<Map<String, dynamic>>.from(
      (account?['inventory']?[list] as List?) ?? const [],
    );
    final error = account?['inventoryError'] as String?;
    final level = leek['level'] as int;
    final chosen = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final buy = ListTile(
          leading: const Icon(Icons.shopping_cart_outlined),
          title: Text(
            kind == 'weapon' ? 'Acheter une arme…' : 'Acheter une puce…',
          ),
          subtitle: const Text('Marché de Leek Wars, en habs'),
          onTap: () => Navigator.pop(ctx, _market),
        );
        final titre = remplace == null
            ? null
            : Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'Remplacer ${remplace.$2} par :',
                  style: Theme.of(ctx).textTheme.titleSmall,
                ),
              );
        if (inv.isEmpty) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?titre,
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  chargement ? 'Inventaire en cours de chargement…' : error ?? 'Aucun objet libre de ce type dans l\'inventaire du compte.',
                ),
              ),
              buy,
            ],
          );
        }
        inv.sort(
          (a, b) =>
              ((cat['${kind}_${b['template']}'] as Map?)?['level'] as int? ?? 0)
                  .compareTo(
                    (cat['${kind}_${a['template']}'] as Map?)?['level']
                            as int? ??
                        0,
                  ),
        );
        return ListView(
          shrinkWrap: true,
          children: [
            ?titre,
            for (final it in inv)
              Builder(
                builder: (_) {
                  final info = cat['${kind}_${it['template']}'] as Map?;
                  final name = info?['name'] as String? ?? '#${it['template']}';
                  final need = info?['level'] as int?;
                  final tooHigh = need != null && need > level;
                  final dejaPorte =
                      remplace != null && portes.contains(it['template']);
                  return ListTile(
                    leading: ItemImage(kind: kind, name: name, size: 40),
                    title: Text(itemLabel(info, it['template'])),
                    subtitle: Text(
                      'Niveau ${need ?? '?'}${(it['quantity'] as int? ?? 1) > 1 ? ' · ×${it['quantity']}' : ''}'
                      '${tooHigh ? ' · trop élevé pour ce poireau' : ''}'
                      '${dejaPorte ? ' · déjà porté' : ''}',
                    ),
                    enabled: !tooHigh && !dejaPorte,
                    trailing: IconButton(
                      tooltip: 'Détail de ${itemLabel(info, it['template'])}',
                      icon: const Icon(Icons.info_outline),
                      onPressed: () => showItemDetail(
                        ctx,
                        kind: kind,
                        template: it['template'] as int,
                        stats: (leek['stats'] as Map?) ?? const {},
                        farmerId: leek['farmerId'] as int?,
                      ),
                    ),
                    onTap: () => Navigator.pop(ctx, it['id'] as int),
                  );
                },
              ),
            buy,
          ],
        );
      },
    );
    if (chosen == _market) {
      if (mounted) {
        await _marche(
          kind,
          leek,
          account,
          cat,
          replaces: remplace?.$1['template'] as int?,
        );
      }
    } else if (chosen != null && remplace != null) {
      final pile = inv.firstWhere((p) => p['id'] == chosen);
      await _echanger(kind, pile['template'] as int, remplace.$1, remplace.$2);
    } else if (chosen != null) {
      await _equip(kind, 'add', chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = FirebaseFirestore.instance;
    return StreamBuilder(
      key: ValueKey(_essai),
      stream: db.doc('leeks/${widget.leekId}').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return Scaffold(
            appBar: AppBar(),
            body: EtatErreur(
              'Lecture du poireau impossible.',
              detail: snap.error,
              onRetry: () => setState(() => _essai++),
            ),
          );
        }
        if (snap.hasData && !snap.data!.exists) {
          return Scaffold(
            appBar: AppBar(),
            body: const EtatVide(
              'Ce poireau n\'existe plus : lance une synchro depuis l\'onglet Équipe.',
            ),
          );
        }
        final l = snap.data?.data();
        if (l == null) {
          return Scaffold(appBar: AppBar(), body: const EtatChargement());
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(l['name'] as String),
            actions: const [MenuCompte()],
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(4),
              child: ValueListenableBuilder(
                valueListenable: _busy,
                builder: (_, busy, _) => busy
                    ? const LinearProgressIndicator()
                    : const SizedBox(height: 4),
              ),
            ),
          ),
          body: StreamBuilder(
            stream: db.doc('accounts/${l['farmerId']}').snapshots(),
            builder: (context, accSnap) => ValueListenableBuilder(
              valueListenable: catalog,
              builder: (context, cat, _) {
                final account = accSnap.data?.data();
                final wide =
                    MediaQuery.sizeOf(context).width >= largeurDeuxColonnes;
                final invError = account?['inventoryError'] as String?;
                final chargement = !accSnap.hasData && !accSnap.hasError;

                final entete = [
                  _Entete(leek: l),
                  const SizedBox(height: 16),
                  _Titre('Caractéristiques'),
                  Caracteristiques(
                    leek: l,
                    columns: wide ? 4 : 2,
                    prepare: widget.capitalPrepare,
                  ),
                  const SizedBox(height: 16),
                ];
                final equipement = <Widget>[
                  if (accSnap.hasError)
                    EtatErreur(
                      'Lecture du compte impossible : inventaire inconnu.',
                      detail: accSnap.error,
                      onRetry: () => setState(() => _essai++),
                    ),
                  if (invError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        'Inventaire indisponible : $invError',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  for (final kind in ['weapon', 'chip'])
                    ValueListenableBuilder(
                      valueListenable: _busy,
                      builder: (_, busy, _) => _Equipement(
                        kind: kind,
                        leek: l,
                        cat: cat,
                        busy: busy,
                        onAdd: () => _pick(
                          kind,
                          l,
                          account,
                          cat,
                          chargement: chargement,
                        ),
                        onRemove: (item, name) =>
                            _remove(kind, item, name, l['farmerId'] as int),
                        onReplace: (item, name) => _replace(
                          kind,
                          item,
                          name,
                          l,
                          account,
                          cat,
                          chargement: chargement,
                        ),
                      ),
                    ),
                ];
                final composants = ((l['components'] as List?) ?? const [])
                    .cast<Map>();
                if (composants.isNotEmpty) {
                  equipement.add(
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _Titre('Composants (${composants.length})'),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final c in composants)
                                Chip(
                                  label: Text(
                                    '${c['name'] ?? '#${c['template']}'}',
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                }
                final plusLoin = [
                  _Titre('Comprendre'),
                  _Comprendre(leek: l),
                  const SizedBox(height: 16),
                  _Titre('Agir'),
                  _Agir(leek: l),
                  const SizedBox(height: 16),
                ];
                final combats = [
                  _Titre('Derniers combats'),
                  _DerniersCombats(leekName: l['name'] as String),
                  const SizedBox(height: 16),
                  _Titre('Combats analysés'),
                  _CombatsAnalyses(leekName: l['name'] as String),
                ];
                final left = [...entete, ...plusLoin];
                final right = [...equipement, ...combats];
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: largeurLectureMax,
                        ),
                        child: wide
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: left,
                                    ),
                                  ),
                                  const SizedBox(width: 24),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: right,
                                    ),
                                  ),
                                ],
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  ...entete,
                                  ...equipement,
                                  ...plusLoin,
                                  ...combats,
                                ],
                              ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}

void _ouvrir(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));

/// Ateliers pour comprendre le poireau : évolution des versions, bilan des combats (calculs de HQ, sans effet).
class _Comprendre extends StatelessWidget {
  const _Comprendre({required this.leek});
  final Map<String, dynamic> leek;

  @override
  Widget build(BuildContext context) => Card(
    child: Column(
      children: [
        ListTile(
          leading: const Icon(HqIcons.evolutionVersions),
          title: const Text('Évolution des versions'),
          subtitle: const Text('Victoires et talent, version par version'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () =>
              _ouvrir(context, VersionsPage(leekId: leek['id'] as int)),
        ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(HqIcons.bilanCombats),
          title: const Text('Bilan des 50 derniers combats'),
          subtitle: const Text('Victoires, nuls et défaites comparés'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => ouvrirAnalyse(
            context,
            leekId: leek['id'] as int,
            leekName: leek['name'] as String,
          ),
        ),
      ],
    ),
  );
}

/// Ateliers pour agir sur le poireau : recommandations, réglages de l'IA, combats de test.
class _Agir extends StatelessWidget {
  const _Agir({required this.leek});
  final Map<String, dynamic> leek;

  @override
  Widget build(BuildContext context) => Card(
    child: Column(
      children: [
        ListTile(
          leading: const Icon(HqIcons.recommandations),
          title: const Text('Recommandations'),
          subtitle: ResumeRecommandations(leekId: leek['id'] as int),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _ouvrir(context, RecommandationsPage(leek: leek)),
        ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(Icons.tune),
          title: const Text('Profil et répliques de l\'IA'),
          subtitle: ResumeIa(leekId: leek['id'] as int),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _ouvrir(context, IaPoireauPage(leek: leek)),
        ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(Icons.memory),
          title: const Text('IA jouée'),
          subtitle: const Text(
            'Choisir l\'IA que le poireau joue sur Leek Wars',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => ouvrirIaJouee(context, leek),
        ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(Icons.science_outlined),
          title: const Text('Combats de test'),
          subtitle: _ResumeTests(leekId: leek['id'] as int),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => ouvrirTest(
            context,
            target: {'kind': 'solo', 'leekId': leek['id']},
            label: leek['name'] as String,
          ),
        ),
      ],
    ),
  );
}

/// « Dernière série : 7 V · 2 N · 1 D » des combats de test du poireau, ou « Aucune série ».
class _ResumeTests extends StatelessWidget {
  const _ResumeTests({required this.leekId});
  final int leekId;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: mine('testSeries')
        .where('leekId', isEqualTo: leekId)
        .orderBy('createdAt', descending: true)
        .limit(1)
        .snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        debugPrint('Séries de test du poireau $leekId : ${snap.error}');
        return const Text('Séries de test illisibles');
      }
      if (!snap.hasData) return const Text('…');
      final docs = snap.data!.docs;
      if (docs.isEmpty) return const Text('Aucune série');
      final s = docs.first.data();
      return Text(
        serieEnCours(s)
            ? 'Série en cours : ${s['played'] ?? 0} / ${s['count']}'
            : 'Dernière série : ${bilanSerie(s)}',
      );
    },
  );
}

class _Titre extends StatelessWidget {
  const _Titre(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleMedium
          ?.copyWith(fontWeight: FontWeight.bold),
    ),
  );
}

/// Avatar, nom, niveau, talent, bilan coloré et capital libre.
class _Entete extends StatelessWidget {
  const _Entete({required this.leek});
  final Map<String, dynamic> leek;

  @override
  Widget build(BuildContext context) {
    final l = leek;
    final scheme = Theme.of(context).colorScheme;
    int? n(Object? v) => (v as num?)?.toInt();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LeekAvatar(level: l['level'] as int?, skin: l['skin'], size: 96),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    l['name'] as String,
                    style: Theme.of(context).textTheme.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  CapitalPastille(l['capital']),
                ],
              ),
              Text(
                '${l['farmerName']}${l['teamName'] == null ? '' : ' · équipe ${l['teamName']}'}',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Niv. ${l['level']}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  TalentPastille(l['talent']),
                  PastillesVND(
                    wins: n(l['victories']),
                    draws: n(l['draws']),
                    losses: n(l['defeats']),
                    legende: 'Depuis toujours',
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Armes ou puces portées en cases de 56 px, plus une case vide par emplacement libre (appui = choisir).
class _Equipement extends StatelessWidget {
  const _Equipement({
    required this.kind,
    required this.leek,
    required this.cat,
    required this.busy,
    required this.onAdd,
    required this.onRemove,
    required this.onReplace,
  });
  final String kind;
  final Map<String, dynamic> leek;
  final Map<String, dynamic> cat;
  final bool busy;
  final VoidCallback onAdd;
  final void Function(Map<String, dynamic> item, String name) onRemove;
  final void Function(Map<String, dynamic> item, String name) onReplace;

  @override
  Widget build(BuildContext context) {
    final list = List<Map<String, dynamic>>.from(
      (leek[kind == 'weapon' ? 'weapons' : 'chips'] as List).map(
        (e) => Map<String, dynamic>.from(e as Map),
      ),
    );
    final max = leek[kind == 'weapon' ? 'maxWeapons' : 'maxChips'] as int?;
    // Sans maximum connu, une seule case libre : le serveur tranche.
    final free = max == null ? 1 : (max - list.length).clamp(0, 99);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Titre(
            '${kind == 'weapon' ? 'Armes' : 'Puces'} (${list.length}${max == null ? '' : ' / $max'})',
          ),
          if (free == 0 && list.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'Complet : × pour retirer, ou touche ${kind == 'weapon' ? 'une arme' : 'une puce'} pour la remplacer.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          // Sans espacement : chaque case porte sa marge (pas de 80 px comme avant), pour loger la zone d'appui du ×.
          Wrap(
            children: [
              for (final it in list)
                Builder(
                  builder: (_) {
                    final name =
                        (cat['${kind}_${it['template']}'] as Map?)?['name']
                            as String? ??
                        '#${it['template']}';
                    final label = itemLabel(
                      cat['${kind}_${it['template']}'] as Map?,
                      it['template'],
                    );
                    void detail() => showItemDetail(
                      context,
                      kind: kind,
                      template: it['template'] as int,
                      stats: (leek['stats'] as Map?) ?? const {},
                      farmerId: leek['farmerId'] as int?,
                      onRemove: busy ? null : () => onRemove(it, label),
                      onReplace: busy ? null : () => onReplace(it, label),
                    );
                    return _Case(
                      label: label,
                      tooltip: 'Détail de $label',
                      onTap: detail,
                      onRemove: busy ? null : () => onRemove(it, label),
                      child: ItemImage(kind: kind, name: name, size: 48),
                    );
                  },
                ),
              for (var i = 0; i < free; i++)
                _Case(
                  label: '',
                  tooltip: kind == 'weapon'
                      ? 'Équiper une arme'
                      : 'Équiper une puce',
                  onTap: busy ? null : onAdd,
                  child: Icon(
                    Icons.add,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Case d'équipement : 56 px carrés, nom dessous. Objet porté : × de retrait dans le coin (zone d'appui de 48 px,
/// aspect inchangé), appui sur la case pour sa fiche (« Remplacer… », « Retirer »). Case vide : choix d'un objet.
class _Case extends StatelessWidget {
  const _Case({
    required this.label,
    required this.tooltip,
    required this.child,
    this.onTap,
    this.onRemove,
  });
  final String label;
  final String tooltip;
  final Widget child;
  final VoidCallback? onTap;

  /// Objet porté : bouton × de retrait dans le coin (désactivé pendant une opération).
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final empty = label.isEmpty;
    // 80 px de large et 16 px au-dessus de la case (pas inchangé : 72 px + 8 d'espacement) : la zone d'appui de
    // 48 px du × tient dans la case de grille et ne couvre que le coin de l'objet, pas son centre.
    return SizedBox(
      width: 80,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            height: 72,
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  top: 16,
                  child: Tooltip(
                    message: tooltip,
                    child: InkWell(
                      onTap: onTap,
                      child: Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: empty
                              ? scheme.surfaceContainerLowest
                              : scheme.surface,
                          border: Border.all(
                            color: empty
                                ? scheme.outlineVariant
                                : scheme.outline,
                            width: 1.5,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: child,
                      ),
                    ),
                  ),
                ),
                // × dessiné comme avant (22 px, 8 px au-dessus et à droite du coin de la case), dans une zone
                // d'appui de 48 px.
                if (!empty)
                  Positioned(
                    top: 0,
                    right: 0,
                    width: 48,
                    height: 48,
                    child: Tooltip(
                      message: 'Retirer $label',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onRemove,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 8, right: 16),
                          child: Align(
                            alignment: Alignment.topRight,
                            child: Material(
                              color: scheme.surfaceContainerHigh,
                              shape: Border.all(color: scheme.outline),
                              child: InkWell(
                                onTap: onRemove,
                                child: Padding(
                                  padding: const EdgeInsets.all(3),
                                  child: Icon(
                                    Icons.close,
                                    size: 16,
                                    color: onRemove == null
                                        ? scheme.onSurfaceVariant
                                        : scheme.error,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            width: 64,
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

/// Combats classés et combats de test lus pour « Derniers combats » : les filtres trient parmi eux.
const _classesLus = 50, _testsLus = 20;

enum _Sorte { tous, classes, tests }

enum _Issue { tous, victoires, nuls, defaites }

/// Les 10 derniers combats du poireau, 20 sur demande : combats classés (`fights`) et combats de test (`testFights`),
/// mêlés par date. Filtres : sorte (tous, combats, tests) et résultat (tous, V, N, D), parmi les 50 derniers combats et
/// les 20 derniers combats de test. Un combat de test illisible (index en construction) laisse les autres affichés.
class _DerniersCombats extends StatefulWidget {
  const _DerniersCombats({required this.leekName});
  final String leekName;

  @override
  State<_DerniersCombats> createState() => _DerniersCombatsState();
}

class _DerniersCombatsState extends State<_DerniersCombats> {
  int _essai = 0;
  bool _tout = false;
  _Sorte _sorte = _Sorte.tous;
  _Issue _issue = _Issue.tous;

  bool _garde(Map<String, dynamic> f) {
    final test = f['test'] == true;
    if (_sorte == _Sorte.classes && test) return false;
    if (_sorte == _Sorte.tests && !test) return false;
    if (_issue == _Issue.tous) return true;
    if (f['status'] != 'done') return false;
    return switch (_issue) {
      _Issue.victoires => f['result'] == 'win',
      _Issue.defaites => f['result'] == 'loss',
      _ => f['result'] != 'win' && f['result'] != 'loss',
    };
  }

  Widget _filtres() {
    Widget puce<T>(
      String label,
      T valeur,
      T actuel,
      void Function(T) choisir,
    ) => ChoiceChip(
      label: Text(label),
      selected: valeur == actuel,
      onSelected: (_) => setState(() {
        choisir(valeur);
        _tout = false;
      }),
    );
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (l, v) in [
          ('Tous', _Sorte.tous),
          ('Combats', _Sorte.classes),
          ('Tests', _Sorte.tests),
        ])
          puce(l, v, _sorte, (x) => _sorte = x),
        const SizedBox(width: 12),
        for (final (l, v) in [
          ('Tous', _Issue.tous),
          ('V', _Issue.victoires),
          ('N', _Issue.nuls),
          ('D', _Issue.defaites),
        ])
          puce(l, v, _issue, (x) => _issue = x),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      key: ValueKey(_essai),
      stream: mine('fights')
          .where('usNames', arrayContains: widget.leekName)
          .orderBy('date', descending: true)
          .limit(_classesLus)
          .snapshots(),
      builder: (context, fSnap) => StreamBuilder(
        key: ValueKey('t$_essai'),
        stream: mine('testFights')
            .where('usNames', arrayContains: widget.leekName)
            .orderBy('date', descending: true)
            .limit(_testsLus)
            .snapshots(),
        builder: (context, tSnap) {
          if (fSnap.hasError) {
            return EtatErreur(
              'Lecture des combats impossible.',
              detail: fSnap.error,
              onRetry: () => setState(() => _essai++),
            );
          }
          if (!fSnap.hasData) return const EtatChargement();
          if (tSnap.hasError) {
            debugPrint(
              'Combats de test de ${widget.leekName} illisibles : ${tSnap.error}',
            );
          }
          num date(Map f) => (f['date'] as num?) ?? 0;
          final tous = <Map<String, dynamic>>[
            for (final d in fSnap.data!.docs) d.data(),
            ...?tSnap.data?.docs.map((d) => d.data()),
          ]..sort((a, b) => date(b).compareTo(date(a)));
          final retenus = tous.where(_garde).toList();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _filtres(),
              const SizedBox(height: 8),
              if (tSnap.hasError)
                EtatErreur(
                  'Combats de test illisibles : seuls les combats classés sont affichés.',
                  detail: tSnap.error,
                  onRetry: () => setState(() => _essai++),
                ),
              if (retenus.isEmpty)
                EtatVide(
                  tous.isEmpty
                      ? 'Aucun combat enregistré.'
                      : 'Aucun combat pour ces filtres parmi les $_classesLus derniers combats et les '
                            '$_testsLus derniers combats de test.',
                ),
              for (final f in retenus.take(_tout ? 20 : 10))
                FightTile(
                  f,
                  leekName: widget.leekName,
                  onTap: f['test'] == true
                      ? () => ouvrirAnalyseTest(context, f)
                      : null,
                ),
              if (!_tout && retenus.length > 10)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(() => _tout = true),
                    child: const Text('Voir les 20 derniers'),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Combats lus pour trouver ceux qui ont une analyse rangée.
const _combatsLusPourAnalyses = 100;

/// Combats du poireau qui ont une analyse rangée (journal de l'IA analysé), parmi ses 100 derniers : 10, puis tous sur
/// demande. Un appui ouvre « Analyse du combat », lue sans relancer l'analyse.
class _CombatsAnalyses extends StatefulWidget {
  const _CombatsAnalyses({required this.leekName});
  final String leekName;

  @override
  State<_CombatsAnalyses> createState() => _CombatsAnalysesState();
}

class _CombatsAnalysesState extends State<_CombatsAnalyses> {
  int _essai = 0;
  bool _tout = false;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      key: ValueKey(_essai),
      stream: mine('fights')
          .where('usNames', arrayContains: widget.leekName)
          .orderBy('date', descending: true)
          .limit(_combatsLusPourAnalyses)
          .snapshots(),
      builder: (context, fSnap) {
        if (fSnap.hasError) {
          return EtatErreur(
            'Lecture des combats impossible.',
            detail: fSnap.error,
            onRetry: () => setState(() => _essai++),
          );
        }
        if (!fSnap.hasData) return const EtatChargement();
        final analyses = [
          for (final d in fSnap.data!.docs)
            if (d.data() case final f when combatAnalyse(f)) f,
        ];
        if (analyses.isEmpty) {
          return const EtatVide(
            'Aucun combat analysé parmi les $_combatsLusPourAnalyses derniers. « Demander des constats à Claude » (Statistiques) '
            'ou « Analyser ce combat » (détail d\'un combat) en analysent.',
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${analyses.length} combat${analyses.length > 1 ? 's' : ''} analysé${analyses.length > 1 ? 's' : ''} '
              'parmi les ${fSnap.data!.docs.length} derniers.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            for (final f in analyses.take(_tout ? analyses.length : 10))
              FightTile(
                f,
                leekName: widget.leekName,
                onTap: () => ouvrirAnalyseCombat(context, f),
              ),
            if (!_tout && analyses.length > 10)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => _tout = true),
                  child: Text('Voir les ${analyses.length}'),
                ),
              ),
          ],
        );
      },
    );
  }
}
