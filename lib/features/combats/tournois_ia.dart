import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import 'fight_tile.dart';
import 'lecteur_combat_page.dart';
import 'tournois_evolution.dart';
import 'tournois_jeu.dart';

/// Onglet « Tournois » de l'écran Combats : nos combats du tournoi d'IA de Leek Wars, gardés dans Firestore
/// (`aiTournamentFights`, relevés par `syncAiTournament`). La liste d'une nuit coûte une requête ; le détail et le journal
/// d'un combat (pour le revoir et le faire relire par Claude) se rangent par lots : Leek Wars limite la lecture des combats.
class TournoisIa extends StatefulWidget {
  const TournoisIa({super.key});

  @override
  State<TournoisIa> createState() => _TournoisIaState();
}

/// Combats lus au plus pour un choix de manche et de nuit.
const _maxAffiches = 1500;

class _TournoisIaState extends State<TournoisIa> {
  bool _busy = false;
  String? _etat;

  /// Manche et nuit affichées ; null = toutes (le relevé, lui, lit toujours toutes les manches et toutes les nuits).
  int? _manche;
  int? _nuit;

  /// Résultats affichés : vide = tous.
  final Set<String> _resultats = {};
  int _essai = 0;

  /// Relève les listes, puis range jusqu'à `details` détails (par appels de 40 au plus), défaites d'abord ; s'arrête au
  /// refus de quota de Leek Wars.
  Future<void> _relever(int details) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _etat = 'Relevé en cours…';
    });
    var ranges = 0, nouveaux = 0, nuits = 0;
    try {
      for (var tour = 0; tour < 60; tour++) {
        final reste = details - ranges;
        // Appels courts et repris : une coupure passagère (réseau du téléphone, serveur) est rejouée 3 fois, le relevé
        // reprend où il en était (rien n'est relu).
        Map? rendu;
        for (var essai = 0; rendu == null; essai++) {
          try {
            rendu = await callServer('syncAiTournament', {
              'details': reste > 40 ? 40 : reste,
            }, const Duration(seconds: 110)) as Map;
          } on ServerException catch (e) {
            final passager = const {
              'unavailable',
              'internal',
              'deadline-exceeded',
              'unknown',
            }.contains(e.code);
            if (!passager || essai >= 3 || !mounted) rethrow;
            await Future<void>.delayed(Duration(seconds: 3 << essai));
          }
        }
        final r = rendu;
        final faits = (r['details'] as int?) ?? 0;
        ranges += faits;
        nouveaux += (r['nouveaux'] as int?) ?? 0;
        nuits += (r['listes'] as int?) ?? 0;
        final restants = (r['restants'] as int?) ?? 1;
        final erreurs = (r['erreurs'] as List?) ?? const [];
        final quota = r['quota'] == true;
        if (!mounted) return;
        setState(
          () => _etat = [
            if (r['restants'] != null)
              '$nuits nuits lues, $nouveaux combats ajoutés à la liste, $ranges détails rangés, $restants combats sans détail.',
            if (quota) 'Leek Wars limite la lecture des combats : reprends dans une heure.',
            ...erreurs.map((e) => '$e'),
          ].join('\n'),
        );
        final continuer =
            !quota &&
            erreurs.isEmpty &&
            (r['more'] == true ||
                (faits > 0 && ranges < details && restants > 0));
        if (!continuer) break;
      }
    } catch (e) {
      if (mounted) setState(() => _etat = 'Relevé impossible : $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Vue affichée : 0 la liste des combats du tournoi d'IA, 1 l'évolution de ses classements (`tournois_evolution.dart`),
  /// 2 les tournois du jeu de chaque poireau, éleveur et composition (`tournois_jeu.dart`).
  int _vue = 0;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Combats IA')),
            ButtonSegment(value: 1, label: Text('Évolution IA')),
            ButtonSegment(value: 2, label: Text('Tournois du jeu')),
          ],
          selected: {_vue},
          showSelectedIcon: false,
          onSelectionChanged: (v) => setState(() => _vue = v.first),
        ),
      ),
      const SizedBox(height: 12),
      switch (_vue) {
        1 => const TournoisEvolution(),
        2 => const TournoisJeu(),
        _ => _vueCombats(),
      },
    ],
  );

  Widget _vueCombats() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return StreamBuilder(
      key: ValueKey(_essai),
      stream: FirebaseFirestore.instance
          .doc('aiTournamentMeta/$uid')
          .snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return EtatErreur(
            'Lecture du tournoi impossible.',
            detail: snap.error,
            onRetry: () => setState(() => _essai++),
          );
        }
        if (!snap.hasData) return const EtatChargement();
        final meta = snap.data!.data() ?? const <String, dynamic>{};
        final manches = [
          for (final m in (meta['rounds'] as List?) ?? const [])
            if (m is Map) m,
        ];
        final manche = manches.any((m) => m['id'] == _manche) ? _manche : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _entete(meta),
            const SizedBox(height: 12),
            if (manches.isEmpty)
              const EtatVide(
                'Aucun combat de tournoi relevé pour l\'instant : lance un relevé.',
              )
            else ...[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ChoiceChip(
                    label: const Text('Toutes les manches'),
                    selected: manche == null,
                    onSelected: (_) => setState(() => _manche = null),
                  ),
                  for (final m in manches)
                    ChoiceChip(
                      label: Text(
                        '${m['round'] ?? m['id']} · ${m['modeName'] ?? 'Manche'}',
                      ),
                      selected: m['id'] == manche,
                      onSelected: (_) =>
                          setState(() => _manche = m['id'] as int?),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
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
                  const SizedBox(width: 8),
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
              const SizedBox(height: 12),
              _combats(manche, manches),
            ],
          ],
        );
      },
    );
  }

  Widget _entete(Map<String, dynamic> meta) {
    final scheme = Theme.of(context).colorScheme;
    final semaine = meta['week'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              semaine == null
                  ? 'Tournoi d\'IA'
                  : 'Tournoi d\'IA · semaine du $semaine',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              'Les combats relevés restent dans HQ, avec leur détail et leur journal une fois rangés. '
              'Leek Wars limite la lecture des combats (environ 1 000 par heure, partagés avec la synchro) : '
              'les détails se rangent par lots, défaites d\'abord, et un combat rangé n\'est jamais relu.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.tonal(
                  onPressed: _busy ? null : () => _relever(40),
                  child: const Text('Relever (40 détails)'),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : () => _relever(200),
                  child: const Text('Ranger 200 détails'),
                ),
                if (_busy)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            if (_etat != null) ...[
              const SizedBox(height: 8),
              Text(_etat!, style: TextStyle(color: scheme.onSurfaceVariant)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _combats(int? manche, List<Map> manches) => StreamBuilder(
    key: ValueKey('$manche-$_nuit-$_essai'),
    stream: () {
      var q = mine('aiTournamentFights');
      if (manche != null) q = q.where('roundId', isEqualTo: manche);
      if (_nuit != null) q = q.where('night', isEqualTo: _nuit);
      return q.limit(_maxAffiches);
    }().snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur(
          'Lecture des combats du tournoi impossible.',
          detail: snap.error,
          onRetry: () => setState(() => _essai++),
        );
      }
      if (!snap.hasData) return const EtatChargement();
      final tous = snap.data!.docs.map((d) => d.data()).toList()
        ..sort(
          (a, b) =>
              ((b['date'] as int?) ?? 0).compareTo((a['date'] as int?) ?? 0),
        );
      if (tous.isEmpty) {
        return const EtatVide('Aucun combat relevé pour ce choix.');
      }
      // Bilan par compte, sur toute la nuit (avant le filtre des résultats).
      final comptes = <String, List<int>>{};
      for (final f in tous) {
        final b = comptes.putIfAbsent(
          '${f['farmerName'] ?? f['farmerId']}',
          () => [0, 0, 0, 0],
        );
        b[switch (f['result']) {
          'win' => 0,
          'draw' => 1,
          'loss' => 2,
          _ => 3,
        }]++;
      }
      final vus = _resultats.isEmpty
          ? tous
          : tous.where((f) => _resultats.contains(f['result'])).toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final c in comptes.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '${c.key} : ${c.value[0]} V · ${c.value[1]} N · ${c.value[2]} D'
                '${c.value[3] > 0 ? ' · ${c.value[3]} sans résultat' : ''}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          if (tous.length >= _maxAffiches)
            Text(
              'Affichage limité à $_maxAffiches combats : choisis une manche ou une nuit pour voir les autres.',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 4),
          if (vus.isEmpty) const EtatVide('Aucun combat pour ce filtre.'),
          for (final f in vus) _ligne(f, manches),
        ],
      );
    },
  );

  Widget _ligne(Map<String, dynamic> f, List<Map> manches) {
    final m = manches.where((x) => x['id'] == f['roundId']).firstOrNull;
    final lw = LwColors.of(context);
    final style = lw.result(f['result']);
    final (icon, label) = resultLabel(f['result']);
    final date = f['date'] is int
        ? DateTime.fromMillisecondsSinceEpoch((f['date'] as int) * 1000)
        : null;
    String deux(int v) => v.toString().padLeft(2, '0');
    final quand = date == null
        ? ''
        : '${deux(date.day)}/${deux(date.month)} ${deux(date.hour)}:${deux(date.minute)}';
    final detail = f['detail'];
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
                    '$label · ${f['farmerName'] ?? ''}'
                    '${f['opponent'] != null ? ' contre ${f['opponent']}' : ''}'
                    ' · ${m?['modeName'] ?? 'manche ${f['roundId']}'} nuit ${f['night']}'
                    ' · $quand · combat ${f['id']}',
                  ),
                ),
                if (detail == 'ok')
                  const Pastille('Détail et journal')
                else if (detail == 'sans-journal')
                  const Pastille('Détail sans journal')
                else if (detail == 'echec')
                  const Pastille('Détail refusé'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
