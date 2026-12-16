import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import 'fight_tile.dart';
import 'lecteur_combat_page.dart';

/// Vue « Tournois du jeu » de l'onglet « Tournois » : les tournois quotidiens de chaque poireau, de chaque éleveur et de
/// chaque composition d'équipe (`classicTournaments`, gardés par la synchro des comptes : Leek Wars n'en rend que les 6 ou 7
/// derniers). Un tournoi a 5 tours : une pastille par tournoi dit le stade atteint ; un appui sur une pastille ou sur la
/// liste ouvre les combats du tournoi, à revoir dans le lecteur officiel (`classicTournamentFights`, puis `fightForPlayer`
/// avec `jeu`).

const stadesTournoi = [
  'Seizièmes',
  'Huitièmes',
  'Quarts',
  'Demi-finales',
  'Finale',
  'Vainqueur',
];
const _stadesCourts = ['16es', '8es', 'Quarts', 'Demi', 'Finale', 'Gagné'];

/// Bilan d'une entité sur ses tournois terminés : nombre, tours gagnés en moyenne, meilleur stade.
({int n, double moyenne, int meilleur}) bilanTournois(
  Iterable<Map<String, dynamic>> lignes,
) {
  var n = 0, somme = 0, meilleur = 0;
  for (final l in lignes) {
    final w = l['wins'];
    if (l['done'] != true || w is! int) continue;
    n++;
    somme += w;
    if (w > meilleur) meilleur = w;
  }
  return (n: n, moyenne: n == 0 ? 0 : somme / n, meilleur: meilleur);
}

/// Tournois des `jours` derniers jours avant `maintenant` (champ `date` en secondes) ; `jours` null = tous.
List<Map<String, dynamic>> tournoisDeLaPeriode(
  Iterable<Map<String, dynamic>> lignes,
  DateTime maintenant,
  int? jours,
) {
  final depuis = jours == null
      ? null
      : maintenant.subtract(Duration(days: jours)).millisecondsSinceEpoch ~/
            1000;
  return [
    for (final l in lignes)
      if (l['date'] is int && (depuis == null || (l['date'] as int) >= depuis))
        l,
  ];
}

/// Jour d'un tournoi : « 16/12 », avec l'année si elle n'est pas celle de `maintenant` (« 26/10/2014 »).
String dateTournoi(int secondes, {DateTime? maintenant}) {
  final d = DateTime.fromMillisecondsSinceEpoch(secondes * 1000).toLocal();
  final annee = d.year != (maintenant ?? DateTime.now()).year
      ? '/${d.year}'
      : '';
  return '${d.day}/${d.month}$annee';
}

/// Stade court d'un tournoi pour sa pastille : « 16es » à « Gagné », ou « En cours ».
String stadeCourt(Map<String, dynamic> l) {
  final w = l['wins'];
  if (l['done'] != true) return 'En cours';
  return w is int && w >= 0 && w < _stadesCourts.length
      ? _stadesCourts[w]
      : '?';
}

String _issue(Map<String, dynamic> l) => l['done'] == true
    ? (l['wins'] == 5
          ? 'vainqueur'
          : 'sorti en ${stadesTournoi[l['wins'] as int].toLowerCase()}')
    : 'en cours, ${l['wins']} tours gagnés';

class TournoisJeu extends StatefulWidget {
  const TournoisJeu({super.key});

  @override
  State<TournoisJeu> createState() => _TournoisJeuState();
}

class _TournoisJeuState extends State<TournoisJeu> {
  String _type = 'solo';

  /// Période affichée en jours ; null = tout l'historique.
  int? _jours = 30;
  int _essai = 0;

  static const _types = {
    'solo': 'Poireaux',
    'farmer': 'Éleveurs',
    'team': 'Équipe',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder(
      key: ValueKey(_essai),
      stream: mine('classicTournaments').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return EtatErreur(
            'Tournois du jeu indisponibles.',
            detail: snap.error,
            onRetry: () => setState(() => _essai++),
          );
        }
        if (!snap.hasData) {
          return const EtatChargement(message: 'Chargement des tournois…');
        }
        final toutes = [
          for (final d in snap.data!.docs) {...d.data(), '_doc': d.id},
        ];
        final duType = toutes
            .where(
              (l) =>
                  l['kind'] == _type &&
                  l['date'] is int &&
                  l['wins'] is int &&
                  l['entityId'] is int,
            )
            .toList();
        final lignes = tournoisDeLaPeriode(duType, DateTime.now(), _jours)
          ..sort((a, b) => (a['date'] as int).compareTo(b['date'] as int));
        final noms = <int, String>{
          for (final l in lignes)
            l['entityId'] as int: '${l['entityName'] ?? l['entityId']}',
        };
        final ordre = noms.keys.toList()
          ..sort((a, b) => noms[a]!.compareTo(noms[b]!));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Tournois du jeu',
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tournois quotidiens des poireaux, des éleveurs et de l\'équipe. Leek Wars n\'en montre que les '
                      'derniers : HQ les garde à chaque synchro, l\'historique se construit donc jour après jour.',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final t in _types.entries)
                  ChoiceChip(
                    label: Text(t.value),
                    selected: _type == t.key,
                    onSelected: (_) => setState(() => _type = t.key),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final (jours, nom) in const [
                  (30, '30 derniers jours'),
                  (null, 'Tout'),
                ])
                  ChoiceChip(
                    label: Text(nom),
                    selected: _jours == jours,
                    onSelected: (_) => setState(() => _jours = jours),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (toutes.isEmpty)
              const EtatVide(
                'Pas encore de tournoi relevé : lance une synchro (bouton en haut de l\'écran).',
              )
            else if (duType.isEmpty)
              EtatVide(
                'Aucun tournoi ${_types[_type]!.toLowerCase()} relevé : change de type.',
              )
            else if (lignes.isEmpty)
              EtatVide(
                'Aucun tournoi ${_types[_type]!.toLowerCase()} sur les $_jours derniers jours : choisis « Tout ».',
              )
            else ...[
              _stades(lignes, noms, ordre),
              _liste(lignes),
            ],
          ],
        );
      },
    );
  }

  void _ouvrir(Map<String, dynamic> l) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _CombatsDuTournoi(l),
  );

  /// Couleur d'une pastille selon le stade atteint.
  Color _couleur(Map<String, dynamic> l) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    if (l['done'] != true) return scheme.outline;
    return switch (l['wins']) {
      5 => lw.winText,
      4 => lw.gold,
      2 || 3 => scheme.primary,
      _ => scheme.onSurfaceVariant,
    };
  }

  /// Une ligne par entité : son bilan, puis une pastille par tournoi, du plus ancien au plus récent.
  Widget _stades(
    List<Map<String, dynamic>> lignes,
    Map<int, String> noms,
    List<int> ordre,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall!;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Stade atteint par tournoi · ${_types[_type]}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            Text(
              'Une pastille par tournoi (32 inscrits, 5 tours), du plus ancien au plus récent. '
              'Touche-la pour revoir ses combats.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            for (final id in ordre)
              () {
                final siens = lignes.where((l) => l['entityId'] == id).toList();
                final b = bilanTournois(siens);
                return Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${noms[id]} · ${siens.length} tournoi${siens.length > 1 ? 's' : ''} · '
                        '${b.n == 0 ? 'aucun terminé' : 'meilleur : ${stadesTournoi[b.meilleur].toLowerCase()}'}',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final l in siens)
                            Tooltip(
                              message:
                                  '${dateTournoi(l['date'] as int)} : ${_issue(l)}',
                              child: InkWell(
                                onTap: () => _ouvrir(l),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Pastille(stadeCourt(l), color: _couleur(l)),
                                    Text(
                                      dateTournoi(l['date'] as int),
                                      style: small.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              }(),
          ],
        ),
      ),
    );
  }

  /// Les tournois de la période, du plus récent au plus ancien : un appui montre leurs combats, à revoir dans le lecteur.
  Widget _liste(List<Map<String, dynamic>> lignes) {
    final recents = lignes.reversed.take(60).toList();
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text(
                'Revoir les combats d\'un tournoi',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            for (final l in recents)
              ListTile(
                dense: true,
                leading: const Icon(Icons.play_circle_outline),
                title: Text('${l['entityName'] ?? l['entityId']}'),
                subtitle: Text(
                  '${dateTournoi(l['date'] as int)} · ${_issue(l)}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _ouvrir(l),
              ),
          ],
        ),
      ),
    );
  }
}

/// Combats d'un tournoi du jeu, un par tour joué ; un appui ouvre le combat dans le lecteur officiel.
class _CombatsDuTournoi extends StatefulWidget {
  const _CombatsDuTournoi(this.tournoi);

  final Map<String, dynamic> tournoi;

  @override
  State<_CombatsDuTournoi> createState() => _CombatsDuTournoiState();
}

class _CombatsDuTournoiState extends State<_CombatsDuTournoi> {
  List<Map>? _combats;
  Object? _erreur;

  @override
  void initState() {
    super.initState();
    _charger();
  }

  Future<void> _charger() async {
    setState(() {
      _erreur = null;
      _combats = null;
    });
    try {
      final r = await callServer('classicTournamentFights', {
        'docId': widget.tournoi['_doc'],
      });
      final liste = [
        for (final f in ((r as Map?)?['fights'] as List?) ?? const [])
          if (f is Map) f,
      ];
      if (mounted) setState(() => _combats = liste);
    } catch (e) {
      if (mounted) setState(() => _erreur = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tournoi;
    final combats = _combats;
    final lw = LwColors.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Tournoi de ${t['entityName'] ?? t['entityId']} · ${dateTournoi(t['date'] as int)}',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            if (_erreur != null)
              EtatErreur(
                'Combats du tournoi illisibles.',
                detail: _erreur,
                onRetry: _charger,
              )
            else if (combats == null)
              const EtatChargement(message: 'Lecture du tournoi…')
            else if (combats.isEmpty)
              const EtatVide('Aucun combat trouvé dans ce tournoi.')
            else
              for (final f in combats)
                () {
                  final style = lw.result(f['result']);
                  final (icon, label) = resultLabel(f['result']);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Material(
                      color: style.background,
                      child: ListTile(
                        leading: Icon(icon, color: style.text),
                        title: Text(
                          '${f['stage'] ?? 'Tour ${(f['round'] as int? ?? 0) + 1}'} · $label',
                        ),
                        subtitle: Text(
                          '${f['opponent'] != null ? 'contre ${f['opponent']} · ' : ''}combat ${f['fightId']}',
                        ),
                        trailing: const Icon(Icons.play_arrow),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => LecteurCombatPage({
                              'id': f['fightId'],
                              'jeu': true,
                            }),
                          ),
                        ),
                      ),
                    ),
                  );
                }(),
          ],
        ),
      ),
    );
  }
}
