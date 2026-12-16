import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/theme.dart';
import 'tournoi_ia_calcul.dart';
import 'tournoi_ia_evolution.dart';
import 'tournoi_ia_manche.dart';
import 'tournoi_ia_releve.dart';

/// Vue « Tournoi d'IA » de l'onglet « Tournois » : une semaine du tournoi d'IA de Leek Wars, son classement général et
/// une carte par manche (`aiTournamentResults`, `aiTournamentGeneral`, relevés chaque heure par le serveur). Un appui sur
/// une manche ouvre ses nuits et ses combats (`tournoi_ia_manche.dart`).
class TournoiIaSemaine extends StatefulWidget {
  const TournoiIaSemaine({super.key});

  @override
  State<TournoiIaSemaine> createState() => _TournoiIaSemaineState();
}

class _TournoiIaSemaineState extends State<TournoiIaSemaine> {
  /// Semaine affichée (« 2026-12-07 ») ; null = la plus récente.
  String? _semaine;
  int _essai = 0;
  bool _busy = false;
  String? _etat;

  /// Classements, puis listes des combats (sans détail), comme le relevé automatique.
  Future<void> _relever() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _etat = 'Relevé en cours…';
    });
    var nuits = 0, nouveaux = 0;
    final notes = <String>[];
    void montrer() {
      if (mounted) {
        setState(
          () => _etat = [
            '$nuits classements lus, $nouveaux combats ajoutés.',
            ...notes,
          ].join('\n'),
        );
      }
    }

    try {
      await releverTantQuePlus('syncAiTournamentResults', const {}, (r) {
        nuits += (r['nuits'] as int?) ?? 0;
        if (r['quota'] == true) {
          notes.add(
            'Leek Wars limite les lectures : reprends dans quelques minutes.',
          );
        }
        montrer();
      });
      await releverTantQuePlus('syncAiTournament', const {'details': 0}, (r) {
        nouveaux += (r['nouveaux'] as int?) ?? 0;
        if (r['quota'] == true) {
          notes.add(
            'Leek Wars limite la lecture des combats : reprends dans une heure.',
          );
        }
        notes.addAll([
          for (final e in (r['erreurs'] as List?) ?? const []) '$e',
        ]);
        montrer();
      }, maxAppels: 60);
    } catch (e) {
      if (mounted) setState(() => _etat = 'Relevé impossible : $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    key: ValueKey('resultats-$_essai'),
    stream: mine('aiTournamentResults').snapshots(),
    builder: (context, resultats) => StreamBuilder(
      key: ValueKey('general-$_essai'),
      stream: mine('aiTournamentGeneral').snapshots(),
      builder: (context, general) {
        final erreur = resultats.error ?? general.error;
        if (erreur != null) {
          return EtatErreur(
            'Classements du tournoi d\'IA illisibles.',
            detail: erreur,
            onRetry: () => setState(() => _essai++),
          );
        }
        if (!resultats.hasData || !general.hasData) {
          return const EtatChargement(
            message: 'Chargement des classements du tournoi…',
          );
        }
        return _vue(
          [for (final d in resultats.data!.docs) d.data()],
          [for (final d in general.data!.docs) d.data()],
        );
      },
    ),
  );

  Widget _vue(
    List<Map<String, dynamic>> resultats,
    List<Map<String, dynamic>> general,
  ) {
    final comptes = <int, String>{
      for (final l in [...resultats, ...general])
        if (l['farmerId'] is int)
          l['farmerId'] as int: '${l['farmerName'] ?? l['farmerId']}',
    };
    final ordre = comptes.keys.toList()
      ..sort((a, b) => comptes[a]!.compareTo(comptes[b]!));
    final semaines = semainesTournoi(resultats, general);
    if (semaines.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const EtatVide(
            'Aucun classement du tournoi d\'IA relevé pour l\'instant.',
          ),
          _pied(),
        ],
      );
    }
    final semaine = semaines.contains(_semaine) ? _semaine! : semaines.last;
    final i = semaines.indexOf(semaine);
    final manches = manchesIa(resultats);
    final deLaSemaine = manches.where((m) => m.semaine == semaine).toList();
    final generalSemaine = general.where((g) => g['week'] == semaine).toList();
    final enCours = semaineEnCours(semaine, general, manches);
    final numeros = {
      for (var n = 1; n <= manchesParSemaine; n++) n,
      for (final m in deLaSemaine) m.numero,
    }.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Semaine précédente',
              onPressed: i > 0
                  ? () => setState(() => _semaine = semaines[i - 1])
                  : null,
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Text(
                'Semaine du ${jourCourt(semaine)}${enCours ? ' (en cours)' : ''}',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            IconButton(
              tooltip: 'Semaine suivante',
              onPressed: i < semaines.length - 1
                  ? () => setState(() => _semaine = semaines[i + 1])
                  : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _carteGeneral(generalSemaine, comptes, ordre),
        for (final n in numeros)
          if (deLaSemaine.any((m) => m.numero == n))
            for (final m in deLaSemaine.where((m) => m.numero == n))
              _carteManche(m, manches, semaines, comptes, ordre)
          else
            _carteVide(n),
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            title: const Text(
              'Évolution sur plusieurs semaines',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            children: [
              TournoiIaEvolution(
                manches: manches,
                comptes: comptes,
                ordre: ordre,
              ),
            ],
          ),
        ),
        _pied(),
      ],
    );
  }

  Widget _carte({required List<Widget> children, VoidCallback? onTap}) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    ),
  );

  Text _titre(String t) => Text(
    t,
    style: Theme.of(context).textTheme.titleSmall
        ?.copyWith(fontWeight: FontWeight.bold),
  );

  Text _discret(String t) => Text(
    t,
    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
  );

  Widget _carteGeneral(
    List<Map<String, dynamic>> general,
    Map<int, String> comptes,
    List<int> ordre,
  ) => _carte(
    children: [
      _titre('Classement général'),
      const SizedBox(height: 4),
      for (final f in ordre)
        Text(
          '${comptes[f]} : ${texteGeneral(general.where((g) => g['farmerId'] == f).firstOrNull)}',
        ),
    ],
  );

  Widget _carteVide(int numero) => _carte(
    children: [
      _titre('Manche $numero'),
      const SizedBox(height: 4),
      _discret('Pas encore relevée.'),
    ],
  );

  Widget _carteManche(
    MancheIa m,
    List<MancheIa> manches,
    List<String> semaines,
    Map<int, String> comptes,
    List<int> ordre,
  ) {
    final avant = manchePrecedente(m, manches, semaines);
    final mention = mentionMode(m.mode);
    return _carte(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              TournoiIaManchePage(manche: m, comptes: comptes, ordre: ordre),
        ),
      ),
      children: [
        Row(
          children: [
            Expanded(child: _titre(m.titre)),
            Icon(
              Icons.chevron_right,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ],
        ),
        if (mention != null) _discret(mention),
        const SizedBox(height: 4),
        for (final f in ordre) _ligneCompte(m, avant, f, comptes[f]!),
      ],
    );
  }

  Widget _ligneCompte(MancheIa m, MancheIa? avant, int f, String nom) {
    final nuits = m.lignes[f];
    if (nuits == null || nuits.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text('$nom : pas classé'),
      );
    }
    final ia = [
      for (final n in nuits.keys.toList()..sort())
        if (nuits[n]!['ai'] is String) nuits[n]!['ai'] as String,
    ].lastOrNull;
    final s = m.score(f);
    final sAvant = avant?.score(f);
    final v = s == null || sAvant == null || modeEquipe(m.mode)
        ? null
        : verdict(s.score, s.combats, sAvant.score, sAvant.combats);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '$nom : ${rangManche(nuits)}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (ia != null)
                  TextSpan(
                    text: ' · IA $ia',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                [
                  if (s != null)
                    'score ${pourCent(s.score)} · ${s.combats} combats',
                  if (sAvant != null)
                    'semaine précédente ${pourCent(sAvant.score)}',
                ].join(' · '),
              ),
              if (v != null) _verdict(v),
            ],
          ),
        ],
      ),
    );
  }

  Widget _verdict(Verdict v) {
    final lw = LwColors.of(context);
    final (icone, mot, couleur) = switch (v) {
      Verdict.mieux => (Icons.arrow_upward, 'mieux', lw.winText),
      Verdict.moinsBien => (Icons.arrow_downward, 'moins bien', lw.lossText),
      Verdict.pareil => (
        Icons.drag_handle,
        'pareil',
        Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    };
    return Tooltip(
      message: v == Verdict.pareil
          ? 'L\'écart reste dans la marge d\'erreur des deux semaines.'
          : 'L\'écart dépasse la marge d\'erreur des deux semaines.',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icone, size: 16, color: couleur),
          Text(
            mot,
            style: TextStyle(color: couleur, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  /// Heure du dernier relevé (`aiTournamentMeta/{uid}`, champ `results.at`) et relevé à la demande.
  Widget _pied() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final style = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return StreamBuilder(
      key: ValueKey('meta-$_essai'),
      stream: FirebaseFirestore.instance
          .doc('aiTournamentMeta/$uid')
          .snapshots(),
      builder: (context, snap) {
        final String dernier;
        if (snap.hasError) {
          debugPrint('Dernier relevé du tournoi illisible : ${snap.error}');
          dernier = 'illisible (${snap.error})';
        } else if (!snap.hasData) {
          dernier = '…';
        } else {
          final at = (snap.data!.data()?['results'] as Map?)?['at'];
          dernier = at is Timestamp
              ? dateHeure(at.toDate().toLocal())
              : 'pas encore fait';
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text(
                  'Relevé automatique chaque heure · dernier relevé : $dernier',
                  style: style,
                ),
                TextButton(
                  onPressed: _busy ? null : _relever,
                  child: const Text('Relever maintenant'),
                ),
                if (_busy)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            if (_etat != null) Text(_etat!, style: style),
          ],
        );
      },
    );
  }
}
