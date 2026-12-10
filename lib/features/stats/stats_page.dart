import '../../core/icones.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/appel_claude.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../combats/releve.dart';
import '../combats/sorte.dart';
import '../reglages/cle_claude_dialog.dart';
import '../reglages/menu_compte.dart';
import 'questions_claude.dart';
import 'stats.dart';
import 'stats_cartes.dart';
import 'stats_questions.dart';

/// Combats lus par page (`_StatsPageState._lirePages`) : une page entière pèse environ 20 Mo en mémoire (documents et
/// changements), le temps d'être allégée.
const _parPage = 500;

/// Combats lus au plus pour une période : environ 35 Mo une fois allégés. Au-delà, les plus anciens ne sont pas lus et
/// l'écran le dit.
const maxCombatsLus = 5000;

/// Statistiques en tableau de bord : filtres fixes (poireau, type, période), constats et questions à Claude, puis
/// 7 cartes qui répondent chacune à une question. Calculs dans `stats.dart`, cartes dans `stats_cartes.dart`.
class StatsPage extends StatefulWidget {
  const StatsPage({super.key});

  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage> {
  final _leek = ValueNotifier<String?>(
    null,
  ); // null = tout le compte choisi, ou tous nos poireaux
  final _compte = ValueNotifier<int?>(null); // null = tous les comptes
  final _type = ValueNotifier<Sorte?>(
    null,
  ); // null = toutes les sortes (défaut)
  final _jours = ValueNotifier<int?>(30); // null = tout
  final _version = ValueNotifier<String?>(
    null,
  ); // commit ; null = toutes les versions

  /// Relevé des combats du périmètre affiché : à l'ouverture (tous les comptes), puis à la demande. Les combats sont
  /// relus à la fin de chaque relevé (`_suivreReleve`).
  final _releve = Releve();

  /// Fil de questions à Claude en cours : gardé quand les filtres changent.
  final _questions = QuestionsStats();

  /// Incrémenté par « Réessayer » : recrée les flux des comptes et des poireaux après une erreur.
  int _essai = 0;

  /// Combats terminés de la période, hors test et hors défi, allégés (`combatPourStats`) ; null avant la première lecture.
  List<Map<String, dynamic>>? _combats;
  Object? _erreurCombats;

  /// Date du plus ancien combat lu quand le plafond [maxCombatsLus] est atteint, sinon null.
  DateTime? _tronqueDepuis;

  /// Lecture des combats en cours : les cartes gardent la précédente jusqu'à la fin.
  final _enLecture = ValueNotifier(false);

  /// Numéro de la dernière lecture lancée, et sa fin : une lecture dépassée par une plus récente attend celle-ci.
  int _lecture = 0;
  Future<void> _derniere = Future.value();

  /// Le relevé était en cours à sa dernière notification : sa fin relance la lecture.
  bool _releveEnCours = false;

  /// Analyse des journaux en lot en cours : l'écran montre la progression, puis les combats sont relus et les cartes
  /// calculées une fois, à la fin.
  final _lot = ValueNotifier(false);
  late final _lotApi = LotJournaux(
    debut: () {
      if (mounted) _lot.value = true;
    },
    fin: _finLot,
  );

  @override
  void initState() {
    super.initState();
    _lire();
    _jours.addListener(_lire);
    _releve.addListener(_suivreReleve);
    _releve.lancer(const {}, 'Tous les comptes');
  }

  /// Fin d'un relevé : les combats rangés entre-temps (par lui ou par l'archivage planifié) sont relus, une fois.
  void _suivreReleve() {
    final avant = _releveEnCours;
    _releveEnCours = _releve.enCours;
    if (avant && !_releveEnCours) _lire();
  }

  /// Lit les combats de la période choisie (lecture ponctuelle, pas d'écoute) : à l'ouverture, au changement de période,
  /// à la fin d'un relevé ou d'une analyse en lot, et par « Réessayer ». Rend la fin de la lecture la plus récente.
  Future<void> _lire() => _derniere = _lirePages(++_lecture, _jours.value);

  /// Pages de [_parPage] combats, du plus récent au plus ancien, [maxCombatsLus] au plus. Chaque page est allégée avant
  /// la suivante : la mémoire ne garde jamais qu'une page entière. Une écoute de tous les combats renvoyait l'ensemble à
  /// chaque combat écrit par un relevé (plus de 2 600 documents, environ 50 Mo par envoi) : l'app était tuée.
  Future<void> _lirePages(int lecture, int? jours) async {
    _enLecture.value = true;
    try {
      var q = mine('fights').where('status', isEqualTo: 'done');
      if (jours != null) {
        final depuis = DateTime.now().subtract(Duration(days: jours));
        q = q.where(
          'date',
          isGreaterThanOrEqualTo: depuis.millisecondsSinceEpoch ~/ 1000,
        );
      }
      q = q.orderBy('date', descending: true);
      final lus = <Map<String, dynamic>>[];
      var n = 0;
      var plein = false;
      DocumentSnapshot<Map<String, dynamic>>? dernier;
      while (true) {
        final page = await (dernier == null ? q : q.startAfterDocument(dernier))
            .limit(_parPage)
            .get();
        if (!mounted) return;
        if (lecture != _lecture) return await _derniere;
        for (final d in page.docs) {
          final f = d.data();
          if (compteEnStats(f)) lus.add(combatPourStats(f));
        }
        n += page.docs.length;
        if (page.docs.length < _parPage) break;
        if (n >= maxCombatsLus) {
          plein = true;
          break;
        }
        dernier = page.docs.last;
      }
      setState(() {
        _combats = lus;
        _erreurCombats = null;
        _tronqueDepuis = plein && lus.isNotEmpty ? dateDe(lus.last) : null;
      });
    } catch (e, s) {
      // Index pas encore construit après un déploiement, réseau, droits : l'écran montre l'erreur et « Réessayer ».
      debugPrint('Lecture des combats impossible : $e\n$s');
      if (!mounted) return;
      if (lecture != _lecture) return await _derniere;
      setState(() => _erreurCombats = e);
    } finally {
      if (mounted && lecture == _lecture) _enLecture.value = false;
    }
  }

  /// Fin du lot : relit les combats (les rapports sont écrits avant la réponse du serveur), affiche les cartes, calculées
  /// une fois, et attend l'image suivante.
  Future<void> _finLot() async {
    if (!mounted) return;
    await _lire();
    if (!mounted) return;
    _lot.value = false;
    await WidgetsBinding.instance.endOfFrame;
  }

  @override
  void dispose() {
    _releve.removeListener(_suivreReleve);
    _jours.removeListener(_lire);
    _enLecture.dispose();
    _lot.dispose();
    _leek.dispose();
    _compte.dispose();
    _type.dispose();
    _jours.dispose();
    _version.dispose();
    _releve.dispose();
    _questions.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Statistiques'),
        actions: const [MenuCompte()],
      ),
      body: StreamBuilder(
        key: ValueKey('comptes$_essai'),
        stream: mine('accounts').snapshots(),
        builder: (context, accSnap) => StreamBuilder(
          key: ValueKey('poireaux$_essai'),
          stream: mine('leeks').snapshots(),
          builder: (context, leekSnap) => _corps(context, accSnap, leekSnap),
        ),
      ),
    );
  }

  Widget _corps(
    BuildContext context,
    AsyncSnapshot<QuerySnapshot<Map<String, dynamic>>> accSnap,
    AsyncSnapshot<QuerySnapshot<Map<String, dynamic>>> leekSnap,
  ) {
    final err = accSnap.error ?? leekSnap.error;
    if (err != null) {
      return EtatErreur(
        'Lecture des comptes impossible.',
        detail: err,
        onRetry: () => setState(() => _essai++),
      );
    }
    if (!accSnap.hasData || !leekSnap.hasData) {
      return const EtatChargement(message: 'Chargement des comptes…');
    }
    final comptes = comptesDe(
      accSnap.data!.docs.map((d) => d.data()),
      leekSnap.data!.docs.map((d) => d.data()),
    );
    // Ordre alphabétique : il fixe aussi la couleur de chaque poireau.
    final nos = [for (final c in comptes) ...c.poireaux]..sort();
    // Fiche de chacun de nos poireaux, par nom : id (navigation) et caractéristiques (carte 7).
    final fiches = <String, Map<String, dynamic>>{
      for (final d in leekSnap.data!.docs)
        if (d.data()['name'] is String) d.data()['name'] as String: d.data(),
    };
    if (_erreurCombats != null) {
      return EtatErreur(
        'Lecture des combats impossible.',
        detail: _erreurCombats,
        onRetry: () {
          setState(() {
            _essai++;
            _erreurCombats = null;
            _combats = null;
          });
          _lire();
        },
      );
    }
    final all = _combats;
    if (all == null) {
      return const EtatChargement(message: 'Chargement des combats…');
    }
    // Période bornée sans combat : les filtres restent affichés, pour l'élargir.
    if (all.isEmpty && _jours.value == null) {
      return const EtatVide(
        'Aucun combat pour l\'instant : HQ range les combats toutes les deux heures, ou lance des combats depuis l\'app.',
      );
    }
    final tronque = _tronqueDepuis;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _leek,
        _compte,
        _type,
        _jours,
        _version,
        _lot,
        catalog,
      ]),
      builder: (context, _) {
        final leek = nos.contains(_leek.value) ? _leek.value : null;
        final compte = comptes.where((c) => c.id == _compte.value).firstOrNull;
        // Seuls nos poireaux comptent : les coéquipiers d'autres fermiers sont aussi dans `us`.
        final parmi = (compte?.poireaux ?? nos).toSet();
        // Versions proposées : celles des combats des autres filtres (période comprise).
        final type = _type.value?.type;
        final versions = versionsPresentes(
          filtrer(
            all,
            type: type,
            jours: _jours.value,
            leek: leek,
            parmi: parmi,
            now: DateTime.now(),
          ),
        );
        final version = versions
            .where((v) => v.cle == _version.value)
            .firstOrNull;
        final fights = filtrer(
          all,
          type: type,
          jours: _jours.value,
          leek: leek,
          parmi: parmi,
          version: version?.cle,
          now: DateTime.now(),
        );
        final base =
            leek ??
            (compte == null ? 'Tous les poireaux' : 'Compte ${compte.nom}');
        // Relevé des comptes du périmètre affiché : celui du poireau, le compte choisi, ou tous.
        final leekId = leek == null ? null : fiches[leek]?['id'];
        final petit = Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
        final releve = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BandeauReleve(
              releve: _releve,
              onActualiser: () => leekId is int
                  ? _releve.lancer({'leekId': leekId}, leek)
                  : compte != null
                  ? _releve.lancer({
                      'farmerIds': [compte.id],
                    }, 'Compte ${compte.nom}')
                  : _releve.lancer(const {}, 'Tous les comptes'),
            ),
            // Écouté à part : le début et la fin d'une lecture ne recalculent pas les cartes.
            ValueListenableBuilder(
              valueListenable: _enLecture,
              builder: (context, enLecture, _) => enLecture
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Lecture des combats de la période…',
                          style: petit,
                        ),
                        const SizedBox(height: 4),
                        const LinearProgressIndicator(),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
            if (tronque != null)
              Text(
                'Plafond de lecture atteint ($maxCombatsLus combats) : les cartes couvrent les combats depuis le '
                '${tronque.day}/${tronque.month} seulement.',
                style: petit,
              ),
          ],
        );
        return _Tableau(
          questions: _questions,
          lot: _lotApi,
          enLot: _lot.value,
          fiches: fiches,
          fights: fights,
          tous: nos,
          parmi: parmi,
          leek: leek,
          scope: version == null ? base : '$base · ${version.libelle}',
          type: type,
          version: version?.cle,
          jours: _jours.value,
          releve: releve,
          catalog: catalog.value,
          filtres: _Filtres(
            comptes: comptes,
            tous: nos,
            leek: leek,
            compte: compte?.id,
            type: _type.value,
            jours: _jours.value,
            onLeek: (v) => _leek.value = v,
            onCompte: (v) {
              _compte.value = v;
              _leek.value = null;
            },
            versions: versions,
            version: version?.cle,
            onType: (v) => _type.value = v,
            onJours: (v) => _jours.value = v,
            onVersion: (v) => _version.value = v,
          ),
        );
      },
    );
  }
}

/// Filtres fixes : poireau (puces), sorte (Tous / Solo / Fermier / Équipe), période (30 j / 90 j / Tout), version d'IA.
class _Filtres extends StatelessWidget {
  const _Filtres({
    required this.comptes,
    required this.tous,
    required this.leek,
    required this.compte,
    required this.type,
    required this.jours,
    required this.onLeek,
    required this.onCompte,
    required this.onType,
    required this.onJours,
    required this.versions,
    required this.version,
    required this.onVersion,
  });
  final List<Compte> comptes;
  final List<String> tous;
  final String? leek;
  final int? compte;
  final ValueChanged<int?> onCompte;

  /// Sorte de combat ; null : toutes.
  final Sorte? type;
  final int? jours;
  final ValueChanged<String?> onLeek;
  final ValueChanged<Sorte?> onType;
  final ValueChanged<int?> onJours;

  /// Versions des combats retenus par les autres filtres (commit, libellé, nombre de combats), la plus récente d'abord.
  final List<VersionPresente> versions;

  /// Commit de la version choisie ; null : toutes.
  final String? version;
  final ValueChanged<String?> onVersion;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ChoiceChip(
          label: const Text('Tous mes poireaux'),
          selected: leek == null && compte == null,
          onSelected: (_) => onCompte(null),
        ),
        // Une ligne par compte : son nom, « Tout le compte », puis ses poireaux.
        for (final c in comptes) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 110,
                child: Text(
                  c.nom,
                  style: Theme.of(context).textTheme.titleSmall,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              ChoiceChip(
                label: const Text('Tout le compte'),
                selected: leek == null && compte == c.id,
                onSelected: (_) => onCompte(c.id),
              ),
              for (final l in c.poireaux)
                ChoiceChip(
                  avatar: CircleAvatar(
                    backgroundColor: couleurPoireau(context, tous, l),
                    radius: 6,
                  ),
                  label: Text(l),
                  selected: leek == l,
                  onSelected: (_) => onLeek(l),
                ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            FiltreSorte(sorte: type, onChanged: onType),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 30, label: Text('30 j')),
                ButtonSegment(value: 90, label: Text('90 j')),
                ButtonSegment(value: 0, label: Text('Tout')),
              ],
              selected: {jours ?? 0},
              onSelectionChanged: (s) => onJours(s.first == 0 ? null : s.first),
            ),
            if (versions.isNotEmpty)
              DropdownButton<String?>(
                value: version,
                hint: const Text('Toutes les versions'),
                onChanged: onVersion,
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Toutes les versions'),
                  ),
                  for (final v in versions)
                    DropdownMenuItem<String?>(
                      value: v.cle,
                      child: Text(
                        '${v.libelle[0].toUpperCase()}${v.libelle.substring(1)} · ${v.n} combat${v.n > 1 ? 's' : ''}',
                      ),
                    ),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

/// Constats de Claude, questions à Claude puis les 7 cartes, sur une colonne (téléphone, ou panneau du fil ouvert)
/// ou deux (grand écran). Le fil s'ouvre en panneau à droite à partir de [largeurPanneauQuestions], sinon en page.
/// Analyse des journaux en lot, pilotée par « Constats Claude » et appliquée par la page : `debut` remplace les cartes par
/// la progression, `fin` relit les combats (rapports compris) puis affiche les cartes.
class LotJournaux {
  const LotJournaux({required this.debut, required this.fin});
  final VoidCallback debut;
  final Future<void> Function() fin;
}

class _Tableau extends StatelessWidget {
  const _Tableau({
    required this.questions,
    required this.lot,
    required this.enLot,
    required this.fiches,
    required this.fights,
    required this.tous,
    required this.parmi,
    required this.leek,
    required this.scope,
    required this.type,
    required this.version,
    required this.jours,
    required this.catalog,
    required this.filtres,
    required this.releve,
  });
  final QuestionsStats questions;
  final LotJournaux lot;

  /// Analyse des journaux en cours : cartes et suggestions pas calculées, seule la progression est montrée.
  final bool enLot;

  /// Nos poireaux (`leeks`), par nom.
  final Map<String, Map<String, dynamic>> fiches;
  final List<Map<String, dynamic>> fights;
  final List<String> tous;
  final Set<String> parmi;
  final String? leek;

  /// Libellé de la sélection : poireau, « Compte X » ou « Tous les poireaux ».
  final String scope;

  /// Type Leek Wars de la sorte choisie ; null : toutes.
  final int? type;

  /// Commit de la version choisie ; null : toutes.
  final String? version;
  final int? jours;
  final Map<String, dynamic> catalog;
  final Widget filtres;

  /// Bandeau du relevé des combats, sous les filtres.
  final Widget releve;

  @override
  Widget build(BuildContext context) {
    final filtresClaude = {
      'type': libelleType(type),
      'periode': jours == null ? 'tout' : '$jours jours',
    };
    Map<String, Object?> resume() => resumePourClaude(
      fights: fights,
      leek: leek,
      parmi: parmi,
      type: type,
      jours: jours,
      nomItem: (k) => itemLabel(catalog[k] as Map?, k),
    );
    final constats = _ConstatsClaude(
      scope: scope,
      filtres: filtresClaude,
      vide: fights.isEmpty,
      resume: resume,
      aAnalyser: combatsAAnalyser(fights),
      lot: lot,
      // Tous les filtres : périmètre (poireau, compte, version), type, période.
      cle: [
        scope,
        type,
        jours,
        leek,
        (parmi.toList()..sort()).join(','),
      ].join('|'),
    );
    final courant = Perimetre(
      scope: scope,
      filtres: filtresClaude,
      kind: Sorte.values.where((s) => s.type == type).firstOrNull?.kind,
      version: version,
      leekNames: leek != null
          ? [leek!]
          : poireauxParCombats(
              fights,
              parmi: parmi,
            ).take(maxPoireauxFil).toList(),
      resume: resume,
      vide: fights.isEmpty,
    );
    final ids = <String, int>{
      for (final e in fiches.entries)
        if (e.value['id'] is int) e.key: e.value['id'] as int,
    };
    final stats = leek == null ? null : fiches[leek]?['stats'] as Map?;
    List<String> suggestions() {
      try {
        return questionsSuggerees(
          fights: fights,
          leek: leek,
          catalog: catalog,
          stats: stats,
          nomItem: (k) => itemLabel(catalog[k] as Map?, k),
        );
      } catch (e, s) {
        // Données d'un combat inattendues : pas de suggestion, erreur journalisée.
        debugPrint('Questions suggérées incalculables : $e\n$s');
        return const [];
      }
    }

    return LayoutBuilder(
      builder: (context, box) => ValueListenableBuilder(
        valueListenable: questions.panneau,
        builder: (context, ouvert, _) {
          final large = box.maxWidth >= largeurPanneauQuestions;
          final panneau = ouvert && large;
          void ouvrir(bool envoyer) {
            if (large) {
              questions.panneau.value = true;
            } else {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => FilQuestionsPage(
                    ctrl: questions,
                    courant: courant,
                    ids: ids,
                  ),
                ),
              );
            }
            if (envoyer) questions.envoyer(context, courant);
          }

          // Panneau ouvert : les cartes passent sur une colonne.
          final wide = !panneau && box.maxWidth >= largeurDeuxColonnes;
          final cartes = enLot
              ? const <Widget>[
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text(
                      'Analyse des journaux en cours : les cartes seront calculées à la fin, sur tous les combats.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ]
              : fights.isEmpty
              ? <Widget>[
                  EtatVide(
                    messageFiltreVide(
                      type: type,
                      jours: jours,
                      leek: scope == 'Tous les poireaux' ? null : scope,
                    ),
                    icon: Icons.filter_alt_off_outlined,
                  ),
                ]
              : _cartes(wide, stats);
          final liste = QuestionSurCarte(
            poser: (titre) {
              questions.question.text = questionSurCarte(titre);
              ouvrir(false);
            },
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                filtres,
                const SizedBox(height: 8),
                Text(
                  'Périmètre : ${libellePerimetre(scope, filtresClaude)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                releve,
                const SizedBox(height: 12),
                constats,
                const SizedBox(height: 12),
                BlocQuestions(
                  ctrl: questions,
                  courant: courant,
                  suggestions: fights.isEmpty || enLot
                      ? const []
                      : suggestions(),
                  ouvrir: ouvrir,
                ),
                const SizedBox(height: 8),
                ...cartes,
              ],
            ),
          );
          if (!panneau) {
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: largeurLectureMax),
                child: liste,
              ),
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: liste),
              const VerticalDivider(width: 1),
              SizedBox(
                width: largeurPanneau,
                child: FilQuestions(
                  ctrl: questions,
                  courant: courant,
                  ids: ids,
                  onFermer: () => questions.panneau.value = false,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _cartes(bool wide, Map? stats) {
    final c = [
      CarteProgression(fights: fights, leek: leek, tous: tous, parmi: parmi),
      CarteMontee(fights: fights, leek: leek, tous: tous, parmi: parmi),
      CarteVersions(fights: fights),
      CarteForts(fights: fights),
      CarteDefaites(fights: fights),
      CarteGaspillage(fights: fights, leek: leek),
      CarteEquipement(
        fights: fights,
        leek: leek,
        catalog: catalog,
        stats: stats,
      ),
    ];
    if (!wide) return c;
    // Deux colonnes : cartes 1 et 2 sur toute la largeur, les autres par paires.
    Widget paire(Widget a, Widget? b) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: a),
        const SizedBox(width: 12),
        Expanded(child: b ?? const SizedBox.shrink()),
      ],
    );
    return [
      c[0],
      c[1],
      paire(c[2], c[3]),
      paire(c[4], c[5]),
      paire(c[6], null),
    ];
  }
}

/// Combats envoyés par appel à `analyzeReports` (200 au plus côté serveur) : petit lot, pour une barre de progression
/// régulière et un arrêt rapide.
const _lotJournaux = 25;

/// « Constats Claude » : dernier décryptage du périmètre (poireau ou « Tous les poireaux ») et bouton « Décrypter
/// avec Claude ». Un appel par clic, après confirmation du coût. Avant l'appel à Claude, HQ analyse le journal des
/// combats du périmètre qui n'ont pas de rapport à jour (`analyzeReports`, Leek Wars seulement) : les cartes et le
/// résumé envoyé à Claude portent alors sur tous les combats.
class _ConstatsClaude extends StatefulWidget {
  const _ConstatsClaude({
    required this.scope,
    required this.filtres,
    required this.resume,
    required this.vide,
    required this.aAnalyser,
    required this.cle,
    required this.lot,
  });

  final String scope;
  final Map<String, Object?> filtres;
  final Map<String, Object?> Function() resume;

  /// Aucun combat dans les filtres : rien à décrypter.
  final bool vide;

  /// Ids des combats du périmètre dont le journal reste à analyser (`combatsAAnalyser`), recalculés par le flux.
  final List<int> aAnalyser;

  /// Clé de tous les filtres : si elle change pendant l'analyse, Claude n'est pas appelé.
  final String cle;

  /// Suspend le calcul des cartes pendant l'analyse en lot (`LotJournaux`).
  final LotJournaux lot;

  @override
  State<_ConstatsClaude> createState() => _ConstatsClaudeState();
}

class _ConstatsClaudeState extends State<_ConstatsClaude>
    with AutomaticKeepAliveClientMixin {
  final _busy = ValueNotifier(false);

  /// Analyse des journaux en cours : (faits, total), sinon null.
  final _progres = ValueNotifier<(int, int)?>(null);

  /// « Arrêter » demandé : l'analyse s'arrête après l'appel en cours.
  final _arret = ValueNotifier(false);

  // Gardé en vie hors de l'écran pendant le travail : défiler vers les cartes n'arrête pas l'analyse.
  @override
  bool get wantKeepAlive => _busy.value;

  @override
  void initState() {
    super.initState();
    _busy.addListener(updateKeepAlive);
  }

  @override
  void dispose() {
    _busy.dispose();
    _progres.dispose();
    _arret.dispose();
    super.dispose();
  }

  void _message(String texte) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texte)));
  }

  /// Analyse les journaux de `ids` par lots, tant qu'il en reste ; les rapports sont écrits avant chaque réponse, la page
  /// les relit à la fin du lot (`LotJournaux.fin`). Rend false si l'éleveur a arrêté : le décryptage est alors annulé. La
  /// boucle s'arrête : chaque appel retire de la file les combats traités, et un appel qui n'en traite aucun, ou qui
  /// atteint le plafond, l'arrête.
  Future<bool> _analyserJournaux(List<int> ids) async {
    final total = ids.length;
    var file = ids;
    var faits = 0, aJour = 0, indisponibles = 0, erreurs = 0;
    var plafond = false;
    _arret.value = false;
    _progres.value = (0, total);
    while (file.isNotEmpty && !_arret.value && mounted) {
      final lot = file.take(_lotJournaux).toList();
      final r = Map<String, dynamic>.from(
        await callServer('analyzeReports', {
          'fightIds': lot,
        }, const Duration(minutes: 6)) as Map,
      );
      int n(String k) => (r[k] as num?)?.toInt() ?? 0;
      final traites = n('traites').clamp(0, lot.length);
      faits += n('faits');
      aJour += n('aJour');
      indisponibles += n('indisponibles');
      erreurs += n('erreurs') + n('recents');
      file = file.sublist(traites);
      _progres.value = (total - file.length, total);
      if (r['plafond'] == true) {
        plafond = true;
        break;
      }
      if (traites == 0) break;
    }
    if (!mounted) return false;
    if (_arret.value) {
      _message(
        'Analyse arrêtée : ${total - file.length} / $total journaux. Décryptage annulé.',
      );
      return false;
    }
    _message(
      'Journaux : $faits analysés, $aJour déjà à jour, $indisponibles plus disponibles, $erreurs en erreur'
      '${plafond ? ' ; plafond du jour atteint, ${file.length} non analysés' : ''}.',
    );
    return mounted;
  }

  Future<void> _run() async {
    final todo = [...widget.aAnalyser];
    final cle = widget.cle;
    final avant = todo.isEmpty
        ? ''
        : 'HQ analyse d\'abord le journal de ${todo.length} combat${todo.length > 1 ? 's' : ''} sur Leek Wars '
              '(non facturé, quelques minutes). ';
    final ok = await confirmerAppelClaude(
      context,
      title: 'Demander des constats à Claude ?',
      body:
          '${avant}Envoie le résumé des 7 cartes de « ${widget.scope} » (${widget.filtres['type']}, '
          '${widget.filtres['periode']}) à Claude (quelques centimes). Il en tire 3 constats au plus.',
      ok: 'Demander',
    );
    if (!ok || !mounted) return;
    _busy.value = true;
    try {
      if (todo.isNotEmpty) {
        // Pendant le lot, l'écran ne montre que la progression ; cartes et résumé sont calculés une fois, à la fin.
        widget.lot.debut();
        final bool fini;
        try {
          fini = await _analyserJournaux(todo);
        } finally {
          await widget.lot.fin();
        }
        if (!fini || !mounted) return;
        if (widget.cle != cle) {
          _message(
            'Filtres changés pendant l\'analyse : relance le décryptage.',
          );
          return;
        }
      }
      await callServer('explainStats', {
        'scope': widget.scope,
        'filtres': widget.filtres,
        'series': widget.resume(),
      }, const Duration(minutes: 5));
    } on ServerException catch (e) {
      // Déjà journalisée par callServer.
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (e, s) {
      // Résumé des cartes incalculable, ou réponse de l'analyse des journaux illisible : journalisé et affiché.
      debugPrint('Décryptage impossible : $e\n$s');
      _message(
        'Décryptage impossible : résumé ou analyse des journaux illisible.',
      );
    } finally {
      if (mounted) {
        _busy.value = false;
        _progres.value = null;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    return StreamBuilder(
      // Pas de tri côté serveur (pas d'index composite) : peu d'analyses par périmètre.
      stream: mine('analyses')
          .where('scope', isEqualTo: widget.scope)
          .snapshots(),
      builder: (context, snap) {
        int at(Map d) =>
            (d['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
        final docs = [...?snap.data?.docs.map((d) => d.data())]
          ..sort((a, b) => at(b).compareTo(at(a)));
        // Périmètre complet d'un décryptage : `scope` (poireau ou compte, version) et ses filtres (sorte, période).
        bool memePerimetre(Map d) {
          final f = d['filters'] as Map?;
          return f?['type'] == widget.filtres['type'] &&
              f?['periode'] == widget.filtres['periode'];
        }

        final last = docs.where(memePerimetre).firstOrNull;
        // Décryptage rangé pour d'autres filtres : pas affiché, l'écran propose de le redemander.
        final autre = last == null ? docs.firstOrNull : null;
        final date = (last?['createdAt'] as Timestamp?)?.toDate().toLocal();
        final constats = constatsDe(last);
        final f = last?['filters'] as Map?;
        final Widget corps;
        if (snap.hasError) {
          corps = EtatErreur(
            'Lecture des décryptages impossible.',
            detail: snap.error,
            // Le flux est recréé à chaque rendu : redessiner suffit à relancer la lecture.
            onRetry: () => setState(() {}),
          );
        } else if (autre != null) {
          final fa = autre['filters'] as Map?;
          corps = Text(
            'Aucun constat pour ces filtres : le dernier décryptage de « ${widget.scope} » porte sur '
            '${_combats(fa?['type'])}, ${fa?['periode'] ?? '?'}. Redemande-le pour '
            '${_combats(widget.filtres['type'])}, ${widget.filtres['periode']}.',
          );
        } else if (last != null && constats == null) {
          corps = const Text('Ancien décryptage : relance-le.');
        } else if (constats == null || constats.isEmpty) {
          corps = const Text(
            'Aucun constat. Décrypte tes combats pour obtenir 3 pistes.',
          );
        } else {
          corps = LayoutBuilder(
            builder: (context, box) {
              final cartes = [for (final c in constats) _CarteConstat(c)];
              if (box.maxWidth >= largeurDeuxColonnes) {
                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, c) in cartes.indexed) ...[
                        if (i > 0) const SizedBox(width: 8),
                        Expanded(child: c),
                      ],
                    ],
                  ),
                );
              }
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, c) in cartes.indexed) ...[
                        if (i > 0) const SizedBox(width: 8),
                        SizedBox(width: 280, child: c),
                      ],
                    ],
                  ),
                ),
              );
            },
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    date == null
                        ? 'Constats Claude'
                        : 'Constats Claude du ${date.day}/${date.month}',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                // Décryptage lancé avant l'arrivée sur l'écran (marqueur du serveur) : bouton désactivé, les constats
                // s'affichent à leur arrivée.
                SuiviAppelClaude(
                  cle: 'stats-explain',
                  builder: (_, appel) => ValueListenableBuilder(
                    valueListenable: _busy,
                    builder: (_, busy, _) => FilledButton.tonalIcon(
                      onPressed: busy || appel != null || widget.vide
                          ? null
                          : _run,
                      icon: busy || appel != null
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(HqIcons.claude),
                      label: Text(
                        busy
                            ? 'Claude réfléchit…'
                            : appel != null
                            ? 'Claude travaille encore…'
                            : 'Demander des constats à Claude',
                      ),
                    ),
                  ),
                ),
              ],
            ),
            ValueListenableBuilder(
              valueListenable: _progres,
              builder: (context, p, _) => p == null
                  ? const SizedBox.shrink()
                  : _ProgresJournaux(faits: p.$1, total: p.$2, arret: _arret),
            ),
            if (constats != null && constats.isNotEmpty && f != null)
              Text(
                'Sur ${_combats(f['type'])}, ${f['periode'] ?? '?'}.',
                style: theme.textTheme.bodySmall,
              ),
            const SizedBox(height: 8),
            corps,
          ],
        );
      },
    );
  }
}

/// « tous les combats », « les combats solo » : sorte d'un décryptage (`filters.type`).
String _combats(Object? type) =>
    type == 'tous' ? 'tous les combats' : 'les combats ${type ?? '?'}';

/// Barre « Analyse des journaux : X / N » et bouton Arrêter (effet après l'appel en cours).
class _ProgresJournaux extends StatelessWidget {
  const _ProgresJournaux({
    required this.faits,
    required this.total,
    required this.arret,
  });
  final int faits, total;
  final ValueNotifier<bool> arret;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Analyse des journaux : $faits / $total',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 4),
              LinearProgressIndicator(value: total == 0 ? null : faits / total),
            ],
          ),
        ),
        const SizedBox(width: 8),
        ValueListenableBuilder(
          valueListenable: arret,
          builder: (_, arrete, _) => TextButton(
            onPressed: arrete ? null : () => arret.value = true,
            child: Text(arrete ? 'Arrêt…' : 'Arrêter'),
          ),
        ),
      ],
    ),
  );
}

/// Un constat : chiffre en gras, texte, pastille de confiance, action proposée.
class _CarteConstat extends StatelessWidget {
  const _CarteConstat(this.c);
  final Constat c;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final (label, color) = switch (c.confiance) {
      'forte' => ('confiance forte', lw.winText),
      'moyenne' => ('confiance moyenne', lw.gold),
      _ => ('indice', theme.colorScheme.onSurfaceVariant),
    };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [Pastille(label, color: color)]),
            const SizedBox(height: 8),
            Text.rich(
              TextSpan(
                children: [
                  if (c.chiffre.isNotEmpty)
                    TextSpan(
                      text: '${c.chiffre} ',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  TextSpan(text: c.texte),
                ],
              ),
              style: theme.textTheme.bodyMedium,
            ),
            if (c.action.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '→ ${c.action}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
