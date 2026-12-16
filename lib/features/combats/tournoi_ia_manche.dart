import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/theme.dart';
import '../reglages/menu_compte.dart';
import 'fight_tile.dart';
import 'lecteur_combat_page.dart';
import 'tournoi_ia_calcul.dart';
import 'tournoi_ia_releve.dart';

/// Page d'une manche du tournoi d'IA : rang et score de chaque compte nuit par nuit, puis les combats de la manche
/// (`aiTournamentFights` filtrés par `roundId`), défaites d'abord ; un appui ouvre le combat dans le lecteur officiel.
class TournoiIaManchePage extends StatefulWidget {
  const TournoiIaManchePage({
    super.key,
    required this.manche,
    required this.comptes,
    required this.ordre,
  });

  final MancheIa manche;
  final Map<int, String> comptes;
  final List<int> ordre;

  @override
  State<TournoiIaManchePage> createState() => _TournoiIaManchePageState();
}

class _TournoiIaManchePageState extends State<TournoiIaManchePage> {
  /// Résultats affichés : vide = tous.
  final Set<String> _resultats = {};
  int? _compte;
  int? _nuit;
  int _essai = 0;
  bool _busy = false;
  String? _etat;

  MancheIa get _m => widget.manche;

  /// Range le détail et le journal des combats de la manche (défaites d'abord, choisies par le serveur), par lots de 40.
  Future<void> _ranger() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _etat = 'Rangement en cours…';
    });
    var ranges = 0;
    try {
      await releverTantQuePlus(
        'syncAiTournament',
        {'details': 40, 'roundId': _m.id},
        (r) {
          ranges += (r['details'] as int?) ?? 0;
          if (!mounted) return;
          setState(
            () => _etat = [
              '$ranges détails rangés'
                  '${r['restants'] != null ? ', ${r['restants']} combats encore sans détail' : ''}.',
              if (r['quota'] == true) 'Leek Wars limite la lecture des combats : reprends dans une heure.',
              for (final e in (r['erreurs'] as List?) ?? const []) '$e',
            ].join('\n'),
          );
        },
      );
    } catch (e) {
      if (mounted) setState(() => _etat = 'Rangement impossible : $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text('${_m.titre} · semaine du ${jourCourt(_m.semaine)}'),
      actions: const [MenuCompte()],
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: largeurLectureMax),
          child: StreamBuilder(
            key: ValueKey(_essai),
            stream: mine('aiTournamentFights')
                .where('roundId', isEqualTo: _m.id)
                .snapshots(),
            builder: (context, snap) {
              final List<Widget> corps;
              if (snap.hasError) {
                corps = [
                  SliverToBoxAdapter(
                    child: EtatErreur(
                      'Combats de la manche illisibles.',
                      detail: snap.error,
                      onRetry: () => setState(() => _essai++),
                    ),
                  ),
                ];
              } else if (!snap.hasData) {
                corps = const [
                  SliverToBoxAdapter(
                    child: EtatChargement(message: 'Lecture des combats…'),
                  ),
                ];
              } else {
                corps = _combats([for (final d in snap.data!.docs) d.data()]);
              }
              return CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                    sliver: SliverList.list(children: _nuits()),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                    sliver: SliverMainAxisGroup(slivers: corps),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );

  /// Un petit tableau par compte : rang et score de chaque nuit.
  List<Widget> _nuits() {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall!;
    final mention = mentionMode(_m.mode);
    Widget cellule(String t, {bool gras = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 2),
      child: Text(
        t,
        style: gras ? small.copyWith(fontWeight: FontWeight.bold) : small,
      ),
    );
    return [
      if (mention != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            mention,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      for (final f in widget.ordre)
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: () {
              final nuits = _m.lignes[f];
              final s = _m.score(f);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${widget.comptes[f]} : ${nuits == null ? 'pas classé' : rangManche(nuits)}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  if (s != null)
                    Text(
                      'score de la manche ${pourCent(s.score)} · ${s.combats} combats',
                    ),
                  if (nuits != null) ...[
                    const SizedBox(height: 6),
                    Table(
                      defaultColumnWidth: const FlexColumnWidth(),
                      columnWidths: const {0: IntrinsicColumnWidth()},
                      children: [
                        TableRow(
                          children: [
                            cellule(''),
                            for (var n = 1; n <= 4; n++)
                              cellule('Nuit $n', gras: true),
                          ],
                        ),
                        TableRow(
                          children: [
                            cellule('Rang', gras: true),
                            for (var n = 1; n <= 4; n++)
                              cellule(
                                nuits[n] == null
                                    ? '–'
                                    : '${rangTexte(nuits[n]!['position'], null)}\n'
                                          'sur ${nuits[n]!['participants'] ?? '?'}',
                              ),
                          ],
                        ),
                        TableRow(
                          children: [
                            cellule('Score', gras: true),
                            for (var n = 1; n <= 4; n++)
                              cellule(
                                nuits[n]?['score'] is num
                                    ? pourCent(
                                        (nuits[n]!['score'] as num).toDouble(),
                                      )
                                    : '–',
                              ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ],
              );
            }(),
          ),
        ),
    ];
  }

  /// Filtres, liste paresseuse des combats et pied (nombre relevé, rangement des détails).
  List<Widget> _combats(List<Map<String, dynamic>> tous) {
    final scheme = Theme.of(context).colorScheme;
    final discret = TextStyle(color: scheme.onSurfaceVariant);
    if (tous.isEmpty) {
      return [
        const SliverToBoxAdapter(
          child: EtatVide(
            'Combats de cette manche pas encore relevés : ils le seront au prochain relevé automatique.',
          ),
        ),
      ];
    }
    final presents = {for (final f in tous) f['farmerId']};
    final comptes = widget.ordre.where(presents.contains).toList();
    final compte = comptes.contains(_compte) ? _compte : null;
    final vus = trierCombats(
      tous.where(
        (f) =>
            (_resultats.isEmpty || _resultats.contains(f['result'])) &&
            (compte == null || f['farmerId'] == compte) &&
            (_nuit == null || f['night'] == _nuit),
      ),
    );
    return [
      SliverList.list(
        children: [
          Text(
            'Combats de la manche',
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final (cle, nom) in const [
                ('loss', 'Défaites'),
                ('draw', 'Nuls'),
                ('win', 'Victoires'),
              ])
                FilterChip(
                  label: Text(nom),
                  selected: _resultats.contains(cle),
                  onSelected: (v) => setState(
                    () => v ? _resultats.add(cle) : _resultats.remove(cle),
                  ),
                ),
            ],
          ),
          if (comptes.length > 1) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ChoiceChip(
                  label: const Text('Tous les comptes'),
                  selected: compte == null,
                  onSelected: (_) => setState(() => _compte = null),
                ),
                for (final f in comptes)
                  ChoiceChip(
                    label: Text(widget.comptes[f] ?? '$f'),
                    selected: compte == f,
                    onSelected: (_) => setState(() => _compte = f),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              ChoiceChip(
                label: const Text('Toutes les nuits'),
                selected: _nuit == null,
                onSelected: (_) => setState(() => _nuit = null),
              ),
              for (var n = 1; n <= 4; n++)
                ChoiceChip(
                  label: Text('Nuit $n'),
                  selected: _nuit == n,
                  onSelected: (_) => setState(() => _nuit = n),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (vus.isEmpty) const EtatVide('Aucun combat pour ce filtre.'),
        ],
      ),
      SliverList.builder(
        itemCount: vus.length,
        itemBuilder: (context, i) => _ligne(vus[i]),
      ),
      SliverList.list(
        children: [
          const SizedBox(height: 8),
          Text(
            '${tous.length} combats relevés${vus.length < tous.length ? ', ${vus.length} affichés' : ''}.',
            style: discret,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton(
                onPressed: _busy ? null : _ranger,
                child: const Text('Ranger le détail des défaites'),
              ),
              if (_busy)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Lit des combats sur le quota de Leek Wars (environ 1 000 par heure, partagé avec la synchro).',
            style: discret,
          ),
          if (_etat != null) ...[
            const SizedBox(height: 4),
            Text(_etat!, style: discret),
          ],
        ],
      ),
    ];
  }

  Widget _ligne(Map<String, dynamic> f) {
    final lw = LwColors.of(context);
    final style = lw.result(f['result']);
    final (icon, label) = resultLabel(f['result']);
    final nom = f['account'] ?? widget.comptes[f['farmerId']] ?? f['farmerId'];
    final contre = adversaire(f['opponent']);
    final date = f['date'] is num
        ? DateTime.fromMillisecondsSinceEpoch((f['date'] as num).toInt() * 1000)
              .toLocal()
        : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: style.background,
        child: InkWell(
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  LecteurCombatPage({'id': f['id'], 'tournoi': true}),
            ),
          ),
          child: Container(
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: style.color, width: 4)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Icon(icon, size: 18, color: style.text),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$label · $nom${contre != null ? ' contre $contre' : ''}\n'
                    'nuit ${f['night'] ?? '?'}${date != null ? ' · ${dateHeure(date)}' : ''}',
                  ),
                ),
                if (f['detail'] == 'ok')
                  Tooltip(
                    message: 'Détail et journal rangés',
                    child: Icon(
                      Icons.description_outlined,
                      size: 16,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
