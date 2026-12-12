import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/avatar.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../reglages/menu_compte.dart';
import '../stats/stats.dart' show compteEnStats;
import 'poireau_page.dart';

/// Comptes suivis, et leurs poireaux regroupés par équipe.
class ComptesPage extends StatefulWidget {
  const ComptesPage({super.key});

  @override
  State<ComptesPage> createState() => _ComptesPageState();
}

class _ComptesPageState extends State<ComptesPage> {
  final _busy = ValueNotifier<bool>(false);

  /// Incrémenté par « Réessayer » : recrée les flux Firestore après une erreur.
  int _essai = 0;

  void _retry() => setState(() => _essai++);

  Future<void> _run(Future<String> Function() action) async {
    _busy.value = true;
    try {
      final msg = await action();
      _snack(msg);
    } on ServerException catch (e) {
      _snack('Erreur : $e');
    } finally {
      _busy.value = false;
    }
  }

  void _snack(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Future<void> _addAccount() async {
    final login = TextEditingController();
    final password = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ajouter un compte Leek Wars'),
        content: AutofillGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: login,
                autofillHints: const [AutofillHints.username],
                decoration: const InputDecoration(
                  labelText: 'Identifiant ou e-mail',
                ),
              ),
              TextField(
                controller: password,
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                decoration: const InputDecoration(
                  labelText: 'Mot de passe',
                  helperText: 'Vérifié par Leek Wars, puis stocké chiffré côté serveur.',
                ),
                onSubmitted: (_) => Navigator.pop(ctx, true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Ajouter'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (login.text.trim().isEmpty || password.text.isEmpty) {
      _snack('Identifiant et mot de passe requis.');
      return;
    }
    await _run(() async {
      final r = await callServer('addAccount', {
        'login': login.text.trim(),
        'password': password.text,
      }) as Map;
      return 'Compte ${r['name']} ajouté. Lance une synchro pour charger ses poireaux.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Équipe'),
        actions: [const MenuCompte()],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addAccount,
        icon: const Icon(Icons.add),
        label: const Text('Ajouter un compte'),
      ),
      body: StreamBuilder(
        key: ValueKey(_essai),
        stream: mine('accounts').snapshots(),
        builder: (context, accSnap) {
          if (accSnap.hasError) {
            return EtatErreur(
              'Lecture des comptes impossible.',
              detail: accSnap.error,
              onRetry: _retry,
            );
          }
          if (!accSnap.hasData) {
            return const EtatChargement(message: 'Chargement des comptes…');
          }
          final accounts = [...accSnap.data!.docs]
            ..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
          if (accounts.isEmpty) {
            return EtatVide(
              'Aucun compte suivi.',
              icon: Icons.person_add_alt,
              action: FilledButton.icon(
                onPressed: _addAccount,
                icon: const Icon(Icons.add),
                label: const Text('Ajouter un compte'),
              ),
            );
          }
          return StreamBuilder(
            key: ValueKey(_essai),
            stream: mine('leeks').snapshots(),
            builder: (context, leekSnap) {
              if (leekSnap.hasError) {
                return EtatErreur(
                  'Lecture des poireaux impossible.',
                  detail: leekSnap.error,
                  onRetry: _retry,
                );
              }
              final leeks = leekSnap.data?.docs ?? [];
              final tiles = [
                for (final a in accounts)
                  _AccountTile(
                    account: a.data(),
                    leeks: leeks
                        .where((l) => l['farmerId'] == a['farmerId'])
                        .map((l) => l.data())
                        .toList(),
                  ),
              ];
              final wide =
                  MediaQuery.sizeOf(context).width >= largeurDeuxColonnes;
              return ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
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
                                for (final col in [0, 1]) ...[
                                  if (col == 1) const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      children: [
                                        for (
                                          var i = col;
                                          i < tiles.length;
                                          i += 2
                                        )
                                          tiles[i],
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            )
                          : Column(children: tiles),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _AccountTile extends StatelessWidget {
  const _AccountTile({required this.account, required this.leeks});
  final Map<String, dynamic> account;
  final List<Map<String, dynamic>> leeks;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final error = account['lastError'] as String?;
    final synced = (account['syncedAt'] as Timestamp?)?.toDate();
    final team = account['teamName'] as String?;
    leeks.sort((a, b) => (b['level'] as int).compareTo(a['level'] as int));
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: scheme.surfaceContainerHigh,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${account['name']}',
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (team != null)
                      Text(
                        'équipe $team',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    if (account['talent'] != null)
                      TalentPastille(account['talent']),
                    // Habs du compte (lus avec sa session par la synchro) ; absents sans mot de passe.
                    if (account['habs'] is num)
                      Tooltip(
                        message: 'Habs du compte',
                        child: Pastille(
                          '${_milliers((account['habs'] as num).toInt())} habs',
                          // Bleu : distinct de l'or du capital et du gris du talent.
                          color: LwColors.of(context).link,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  synced == null
                      ? 'Jamais synchronisé'
                      : 'Synchronisé le ${_fmt(synced)}',
                  style: text.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber, size: 18, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Dernière synchro en échec : $error',
                      style: TextStyle(color: scheme.error),
                    ),
                  ),
                ],
              ),
            ),
          _BilansRecents(
            farmerId: account['farmerId'] as int,
            poireaux: leeks.length,
            builder: (bilans, erreur) => Column(
              children: [
                for (final l in leeks)
                  _poireau(context, l, bilans?[l['name']], erreur),
              ],
            ),
          ),
          _Inventaire(account: account),
        ],
      ),
    );
  }

  /// Ligne d'un poireau : niveau, talent, bilan de ses derniers combats (`b`, null pendant la lecture), capital libre.
  Widget _poireau(
    BuildContext context,
    Map<String, dynamic> l,
    _Vnd? b,
    bool erreur,
  ) => ListTile(
    leading: LeekAvatar(level: l['level'] as int?, skin: l['skin'], size: 40),
    title: Text(
      l['name'] as String,
      style: const TextStyle(fontWeight: FontWeight.w600),
    ),
    subtitle: Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Niv. ${l['level']}'),
          TalentPastille(l['talent']),
          if (erreur)
            Text(
              'Derniers combats illisibles',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else if (b != null && b.n > 0)
            PastillesVND(
              wins: b.wins,
              draws: b.draws,
              losses: b.losses,
              legende: b.n == _derniers
                  ? '$_derniers derniers combats'
                  : b.n == 1
                  ? 'Dernier combat'
                  : '${b.n} derniers combats',
            )
          else if (b != null)
            Text(
              'Aucun combat récent',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          if (((l['capital'] as num?) ?? 0) > 0) CapitalPastille(l['capital']),
        ],
      ),
    ),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PoireauPage(leekId: l['id'] as int)),
    ),
  );

  static String _fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} à ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

/// Combats récents comptés par poireau sur la carte d'un compte.
const _derniers = 20;

/// Bilan des derniers combats d'un poireau : combats retenus (`n`, au plus [_derniers]) et leurs V / N / D.
typedef _Vnd = ({int n, int wins, int draws, int losses});

/// Bilan des [_derniers] combats terminés (hors combats de test et défis) de chacun des poireaux nommés dans `fights`, lus du
/// plus récent au plus ancien, toutes sortes confondues. Un résultat inconnu occupe sa place parmi les combats, mais
/// n'est compté ni en victoire, ni en nul, ni en défaite.
Map<String, _Vnd> _bilans(Iterable<Map> fights) {
  final out = <String, _Vnd>{};
  for (final f in fights) {
    if (f['status'] != 'done' || !compteEnStats(f)) continue;
    final r = f['result'];
    for (final name in ((f['usNames'] as List?) ?? const []).toSet()) {
      final b = out['$name'] ?? (n: 0, wins: 0, draws: 0, losses: 0);
      if (b.n >= _derniers) continue;
      out['$name'] = (
        n: b.n + 1,
        wins: b.wins + (r == 'win' ? 1 : 0),
        draws: b.draws + (r == 'draw' ? 1 : 0),
        losses: b.losses + (r == 'loss' ? 1 : 0),
      );
    }
  }
  return out;
}

/// Lit les derniers combats d'un compte, une requête pour tous ses poireaux : les [_derniers] × `poireaux` plus récents
/// (index `ownerUid`, `farmerId`, `date`), regroupés par poireau ([_bilans]). Un poireau peu actif peut en avoir moins
/// que [_derniers] dans cette fenêtre : la légende dit alors combien. `builder` reçoit null pendant la lecture.
class _BilansRecents extends StatefulWidget {
  const _BilansRecents({
    required this.farmerId,
    required this.poireaux,
    required this.builder,
  });
  final int farmerId;
  final int poireaux;
  final Widget Function(Map<String, _Vnd>? bilans, bool erreur) builder;

  @override
  State<_BilansRecents> createState() => _BilansRecentsState();
}

class _BilansRecentsState extends State<_BilansRecents> {
  late Stream<QuerySnapshot<Map<String, dynamic>>> _flux = _ouvrir();

  // Flux gardé d'une construction à l'autre : pas de nouvelle lecture quand la carte se reconstruit.
  Stream<QuerySnapshot<Map<String, dynamic>>> _ouvrir() =>
      mine('fights')
          .where('farmerId', isEqualTo: widget.farmerId)
          .orderBy('date', descending: true)
          .limit(_derniers * widget.poireaux.clamp(1, 10))
          .snapshots();

  @override
  void didUpdateWidget(_BilansRecents old) {
    super.didUpdateWidget(old);
    if (old.farmerId != widget.farmerId || old.poireaux != widget.poireaux) {
      _flux = _ouvrir();
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: _flux,
    builder: (context, snap) {
      if (snap.hasError) {
        debugPrint(
          'Derniers combats du compte ${widget.farmerId} illisibles : ${snap.error}',
        );
        return widget.builder(null, true);
      }
      return widget.builder(
        snap.hasData ? _bilans(snap.data!.docs.map((d) => d.data())) : null,
        false,
      );
    },
  );
}

/// Inventaire du compte : armes et puces non équipées, avec quantité et niveau requis.
class _Inventaire extends StatelessWidget {
  const _Inventaire({required this.account});
  final Map<String, dynamic> account;

  @override
  Widget build(BuildContext context) {
    final inv = account['inventory'] as Map?;
    final error = account['inventoryError'] as String?;
    final weapons = (inv?['weapons'] as List?) ?? [];
    final chips = (inv?['chips'] as List?) ?? [];
    final composants = (inv?['components'] as List?) ?? [];
    final loadouts = (account['loadouts'] as List?) ?? [];
    final garden = account['garden'] as Map?;
    return ExpansionTile(
      leading: const Icon(Icons.inventory_2_outlined),
      title: Text(
        inv == null
            ? 'Inventaire'
            : 'Inventaire · ${weapons.length} arme(s), ${chips.length} puce(s)'
                  '${garden?['fights'] == null ? '' : ' · ${garden!['fights']} combat(s) restant(s)'}',
      ),
      subtitle: error == null
          ? null
          : Text(
              'Indisponible : $error',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ValueListenableBuilder(
          valueListenable: catalog,
          builder: (context, cat, _) {
            Widget group(String kind, List items) {
              if (items.isEmpty) {
                return Text(
                  kind == 'weapon'
                      ? 'Aucune arme libre.'
                      : 'Aucune puce libre.',
                );
              }
              final sorted = [...items.cast<Map>()]
                ..sort(
                  (a, b) =>
                      ((cat['${kind}_${a['template']}'] as Map?)?['level'] ?? 0)
                          .compareTo(
                            (cat['${kind}_${b['template']}']
                                    as Map?)?['level'] ??
                                0,
                          ),
                );
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final it in sorted)
                    Builder(
                      builder: (_) {
                        final c = cat['${kind}_${it['template']}'] as Map?;
                        final name =
                            c?['name'] as String? ?? '#${it['template']}';
                        final label = itemLabel(c, it['template']);
                        final q = it['quantity'] as int? ?? 1;
                        return Chip(
                          avatar: ItemImage(kind: kind, name: name, size: 24),
                          label: Text(
                            '$label${q > 1 ? ' ×$q' : ''}${c?['level'] == null ? '' : ' · niv ${c!['level']}'}',
                          ),
                        );
                      },
                    ),
                ],
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Armes', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 4),
                group('weapon', weapons),
                const SizedBox(height: 12),
                Text('Puces', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 4),
                group('chip', chips),
                if (composants.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Composants libres',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final c in composants.cast<Map>())
                        Chip(
                          label: Text(
                            '${c['name'] ?? '#${c['template']}'}'
                            '${(c['quantity'] as int? ?? 1) > 1 ? ' ×${c['quantity']}' : ''}',
                          ),
                        ),
                    ],
                  ),
                ],
                if (loadouts.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Équipements nommés',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  for (final l in loadouts.cast<Map>())
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '${l['name']}',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            TextSpan(text: ' · ${_contenuLoadout(l, cat)}'),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            );
          },
        ),
      ],
    );
  }
}

/// Contenu d'un équipement nommé : noms des armes, puis des puces, puis des composants.
String _contenuLoadout(Map l, Map<String, dynamic> cat) {
  String noms(String kind, Object? ids) => ((ids as List?) ?? const [])
      .map((id) => itemLabel(cat['${kind}_$id'] as Map?, id))
      .join(', ');
  final comps = ((l['components'] as List?) ?? const [])
      .cast<Map>()
      .map((c) => '${c['name'] ?? '#${c['template']}'}')
      .join(', ');
  return [
    noms('weapon', l['weapons']),
    noms('chip', l['chips']),
    comps,
  ].where((s) => s.isNotEmpty).join(' · ');
}

/// « 67 850 » : entier avec une espace fine entre les milliers.
String _milliers(int n) {
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write('\u202f');
    b.write(s[i]);
  }
  return b.toString();
}
