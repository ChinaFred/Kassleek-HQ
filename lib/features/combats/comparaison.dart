import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/icones.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../deploiement/journal.dart' show ouvrirGithub;

/// Tour divergent d'une comparaison : ce qui a été joué, ce que la version actuelle jouerait, en quoi ça diverge.
class TourCompare {
  const TourCompare({
    required this.tour,
    required this.joue,
    required this.rejoue,
    this.resume,
    this.ptJoue,
    this.ptRejoue,
    this.ptMax,
    this.pmJoue,
    this.pmRejoue,
    this.pmMax,
    this.incertain = false,
  });
  final int tour;
  final List<String> joue;
  final List<String> rejoue;
  final String? resume;
  final int? ptJoue, ptRejoue, ptMax, pmJoue, pmRejoue, pmMax;

  /// État du début de tour ou mémoire de l'IA reconstruits sans certitude (`etat.fidele` ou `etat.memoireFidele` faux).
  final bool incertain;
}

class PoireauCompare {
  const PoireauCompare({
    required this.nom,
    required this.compares,
    required this.identiques,
    required this.divergents,
    this.erreur,
  });
  final String? nom;
  final int compares;
  final int identiques;
  final List<TourCompare> divergents;
  final String? erreur;
}

/// Comparaison rangée par le serveur (`turnReplays/{id}.resultat`, format `rejeu-tour/1` validé et borné).
class Comparaison {
  const Comparaison({
    required this.version,
    required this.poireaux,
    required this.limites,
    required this.toursOmis,
  });
  final String? version;
  final List<PoireauCompare> poireaux;
  final List<String> limites;
  final List<String> toursOmis;
}

int? _int(Object? v) => v is num ? v.toInt() : null;
String? _str(Object? v) => v is String ? v : null;
List<String> _strs(Object? v) =>
    v is List ? [for (final x in v) x is String ? x : '$x'] : const [];

/// Lit le résultat rangé (texte JSON). Lève [FormatException] s'il est illisible.
Comparaison lireComparaison(String resultat) {
  final r = jsonDecode(resultat);
  if (r is! Map || r['poireaux'] is! List) {
    throw const FormatException('Comparaison illisible.');
  }
  final version = r['version'];
  return Comparaison(
    version: version is Map
        ? _str(version['commit']) ?? _str(version['ref'])
        : null,
    poireaux: [
      for (final p in (r['poireaux'] as List).whereType<Map>()) _poireau(p),
    ],
    limites: _strs(r['limites']),
    toursOmis: r['tronque'] is Map
        ? _strs((r['tronque'] as Map)['toursOmis'])
        : const [],
  );
}

PoireauCompare _poireau(Map p) {
  final tours = ((p['tours'] as List?) ?? const []).whereType<Map>().toList();
  return PoireauCompare(
    nom: _str(p['nom']),
    erreur: _str(p['erreur']),
    compares: tours.where((t) => t['identique'] is bool).length,
    identiques: tours.where((t) => t['identique'] == true).length,
    divergents: [
      for (final t in tours)
        if (t['identique'] == false) _tour(t),
    ],
  );
}

TourCompare _tour(Map t) {
  final etat = t['etat'] is Map ? t['etat'] as Map : const {};
  final joue = t['joue'] is Map ? t['joue'] as Map : const {};
  final rejoue = t['rejoue'] is Map ? t['rejoue'] as Map : const {};
  return TourCompare(
    tour: _int(t['tour']) ?? 0,
    joue: _strs(joue['actions']),
    rejoue: _strs(rejoue['actions']),
    resume: _str(t['resume']),
    ptJoue: _int(joue['pt']),
    ptRejoue: _int(rejoue['pt']),
    ptMax: _int(etat['pt']),
    pmJoue: _int(joue['pm']),
    pmRejoue: _int(rejoue['pm']),
    pmMax: _int(etat['pm']),
    incertain: etat['fidele'] == false || etat['memoireFidele'] == false,
  );
}

/// « 43 tours identiques sur 48 », « 1 tour identique sur 1 ».
String bilanComparaison(PoireauCompare p) => p.compares == 0
    ? 'Aucun tour comparé.'
    : '${p.identiques} tour${p.identiques > 1 ? 's' : ''} '
          'identique${p.identiques > 1 ? 's' : ''} sur ${p.compares}';

/// « PT 5/10 joués, 2/10 rejoués · PM 4/4 joués, 4/4 rejoués » (total du tour omis s'il est inconnu).
String ressourcesComparees(TourCompare t) {
  String une(String nom, int? joue, int? rejoue, int? max) {
    String v(int? n) => n == null ? '?' : (max == null ? '$n' : '$n/$max');
    return '$nom ${v(joue)} joués, ${v(rejoue)} rejoués';
  }

  return '${une('PT', t.ptJoue, t.ptRejoue, t.ptMax)} · ${une('PM', t.pmJoue, t.pmRejoue, t.pmMax)}';
}

/// Un rejeu en attente depuis plus longtemps est considéré comme perdu : la comparaison peut être relancée. Aligné sur le
/// verrou par combat du serveur (12 min, `LOCK_MS` de `startTurnReplay`), qui n'en rend plus l'identifiant au-delà.
const _attenteMax = Duration(minutes: 12);

/// « Comparer avec la version actuelle » (suites de la page d'analyse) : le workflow du dépôt d'IA rejoue le combat avec la
/// tête de sa branche par défaut (`startTurnReplay`), puis HQ montre les tours où la version actuelle aurait joué autrement.
/// Suivi en direct du dernier `turnReplays` de ce combat ; calcul gratuit.
class ComparaisonVersion extends StatefulWidget {
  const ComparaisonVersion(this.f, {super.key});
  final Map f;

  @override
  State<ComparaisonVersion> createState() => _ComparaisonVersionState();
}

class _ComparaisonVersionState extends State<ComparaisonVersion> {
  bool _lancement = false;
  Object? _erreur;

  // Deux égalités sans orderBy : aucun index composite ; le plus récent est choisi ici.
  late final _suivi = mine('turnReplays')
      .where('fightId', isEqualTo: widget.f['id'])
      .snapshots();

  Future<void> _lancer() async {
    setState(() {
      _lancement = true;
      _erreur = null;
    });
    try {
      await callServer('startTurnReplay', {'fightId': widget.f['id']});
    } catch (e) {
      // Journalisé par callServer (erreur de la fonction) ; affiché sous le bouton.
      debugPrint('Comparaison du combat ${widget.f['id']} refusée : $e');
      if (mounted) setState(() => _erreur = e);
    } finally {
      if (mounted) setState(() => _lancement = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _suivi,
      builder: (context, snap) {
        if (snap.hasError) {
          debugPrint('Suivi de la comparaison : ${snap.error}');
          return Text('Comparaison illisible : ${snap.error}');
        }
        DateTime? quand(Map d) => (d['createdAt'] as Timestamp?)?.toDate();
        final docs = [...?snap.data?.docs.map((d) => d.data())]
          ..sort((a, b) {
            // Horodatage pas encore posé par le serveur : le plus récent.
            final x = quand(a), y = quand(b);
            if (x == null || y == null) return x == null ? -1 : 1;
            return y.compareTo(x);
          });
        final d = docs.firstOrNull;
        final debut = d == null ? null : quand(d);
        final enAttente =
            d?['status'] == 'pending' &&
            (debut == null || DateTime.now().difference(debut) < _attenteMax);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!enAttente)
              TextButton.icon(
                icon: _lancement
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(HqIcons.comparerVersion, size: 18),
                label: Text(
                  _lancement
                      ? 'Lancement du rejeu…'
                      : d == null
                      ? 'Comparer avec la version actuelle'
                      : 'Relancer la comparaison avec la version actuelle',
                ),
                onPressed: _lancement || !snap.hasData ? null : _lancer,
              ),
            if (_erreur != null)
              _texte(context, switch (_erreur) {
                final ServerException e => e.texte,
                final e => '$e',
              }, erreur: true),
            if (d != null) ...[
              if (enAttente)
                _attente(context, d)
              else if (d['status'] == 'pending')
                _texte(
                  context,
                  'Le dernier rejeu a expiré (pas de réponse en ${_attenteMax.inMinutes} minutes) : relance la comparaison.',
                  erreur: true,
                )
              else if (d['status'] == 'error')
                _texte(
                  context,
                  'Comparaison impossible : ${d['error'] ?? 'erreur inconnue.'}',
                  erreur: true,
                )
              else if (d['status'] == 'done')
                _resultat(context, d),
              if (d['runUrl'] is String && (d['runUrl'] as String).isNotEmpty)
                TextButton.icon(
                  icon: const Icon(HqIcons.voirSurGithub, size: 18),
                  label: const Text('Voir le rejeu sur GitHub'),
                  onPressed: () => ouvrirGithub(context, d['runUrl'] as String),
                ),
            ],
            if (d == null && !_lancement && _erreur == null)
              _texte(
                context,
                'Rejoue ce combat avec l\'IA de ton dépôt d\'aujourd\'hui et montre les tours où elle jouerait autrement. '
                'Calcul gratuit sur GitHub, environ une minute.',
                style: theme.textTheme.bodySmall,
              ),
          ],
        );
      },
    );
  }

  Widget _texte(
    BuildContext context,
    String texte, {
    bool erreur = false,
    TextStyle? style,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 12, bottom: 4),
      child: Text(
        texte,
        style:
            style ??
            theme.textTheme.bodySmall?.copyWith(
              color: erreur ? theme.colorScheme.error : null,
            ),
      ),
    );
  }

  Widget _attente(BuildContext context, Map d) {
    return Padding(
      padding: const EdgeInsets.only(left: 12, top: 4, bottom: 4),
      child: Row(
        children: [
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Rejeu en cours sur GitHub : environ une minute.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultat(BuildContext context, Map d) {
    final Comparaison c;
    try {
      c = lireComparaison('${d['resultat']}');
    } on FormatException catch (e) {
      debugPrint('Comparaison du combat ${widget.f['id']} illisible : $e');
      return _texte(context, 'Comparaison illisible : $e', erreur: true);
    }
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(HqIcons.comparerVersion),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Comparaison avec la version actuelle'
                    '${c.version == null ? '' : ' (${c.version})'}',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            for (final p in c.poireaux) ...[
              const SizedBox(height: 8),
              Text(
                '${c.poireaux.length > 1 ? '${p.nom ?? 'Poireau'} : ' : ''}${bilanComparaison(p)}',
                style: theme.textTheme.bodyLarge,
              ),
              if (p.erreur != null)
                Text(
                  p.erreur!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              for (final t in p.divergents)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Tour ${t.tour}${t.incertain ? ' · état incertain à ce tour' : ''}',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: t.incertain ? lw.draw : null,
                        ),
                      ),
                      Text(
                        'Joué : ${t.joue.isEmpty ? 'rien' : t.joue.join(' · ')}',
                      ),
                      Text(
                        'Version actuelle : ${t.rejoue.isEmpty ? 'rien' : t.rejoue.join(' · ')}',
                      ),
                      if (t.resume != null)
                        Text(
                          'Écart : ${t.resume}',
                          style: theme.textTheme.bodySmall,
                        ),
                      Text(
                        ressourcesComparees(t),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
            ],
            if (c.toursOmis.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Sortie abrégée : ${c.toursOmis.length} tour${c.toursOmis.length > 1 ? 's' : ''} non rendu${c.toursOmis.length > 1 ? 's' : ''}.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            if (c.limites.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Ce que cette comparaison ne dit pas'),
                children: [
                  for (final l in c.limites)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: SelectableText(
                        l,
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
