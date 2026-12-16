import '../../core/icones.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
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
import 'stats_jours.dart';
import 'stats_questions.dart';

/// Documents du jour lus par page (`_StatsPageState._lirePeriode`) : 30 j (31 documents) tient dans une page ; une page
/// pèse de 1 à 2 Mo en mémoire (20 à 60 Ko par jour), convertie avant la suivante.
const _parPage = 32;

/// Appels à `refreshStats` qui avancent (90 s de travail chacun au plus) par mise à jour : au-delà, l'écran dit qu'il
/// en reste.
const _maxAppelsMaj = 20;

/// Rappels quand un autre appel du même éleveur travaille (`reprise.etat` = `occupee`), toutes les [_attenteOccupe] :
/// de quoi couvrir un appel entier (300 s au plus).
const _maxAttentes = 80;
const _attenteOccupe = Duration(seconds: 4);

/// Jours forcés par appel, comme le serveur (`MAX_FORCED_DAYS`).
const _maxJoursForces = 40;

/// Reprise de l'historique par le serveur (`statsMeta/{uid}.reprise`) : en cours ou non, jours parcourus.
typedef EtatReprise = ({bool enCours, int jours});

/// Statistiques en tableau de bord : filtres fixes (poireau, type, période), constats et questions à Claude, puis
/// 7 cartes qui répondent chacune à une question. Les totaux viennent des documents du jour (`statsJours`), calculés par
/// le serveur ; calculs dans `stats.dart`, cartes dans `stats_cartes.dart`.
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

  /// Relevé des combats du périmètre affiché : à l'ouverture (tous les comptes), puis à la demande. Sa fin fait
  /// recalculer hier et aujourd'hui (`_suivreReleve`).
  final _releve = Releve();

  /// Fil de questions à Claude en cours : gardé quand les filtres changent.
  final _questions = QuestionsStats();

  /// Incrémenté par « Réessayer » : recrée les flux des comptes et des poireaux après une erreur.
  int _essai = 0;

  /// Totaux de la période (groupes des documents du jour) ; null avant la première lecture.
  StatsPeriode? _periode;
  Object? _erreurLecture;

  /// Reprise de l'historique par le serveur, lue dans `statsMeta` puis dans les réponses de `refreshStats`.
  EtatReprise? _reprise;

  /// Lecture des totaux en cours : les cartes gardent la précédente jusqu'à la fin.
  final _enLecture = ValueNotifier(false);

  /// Numéro de la dernière lecture lancée, et sa fin : une lecture dépassée par une plus récente attend celle-ci.
  int _lecture = 0;
  Future<void> _derniere = Future.value();

  /// Mise à jour des totaux par le serveur en cours (`refreshStats`), en arrière-plan.
  final _majActive = ValueNotifier(false);

  /// Ce que la dernière mise à jour n'a pas pu faire (jours en échec, abandonnés, appel refusé), dit une fois.
  final _avisMaj = ValueNotifier<String?>(null);
  final _avisVus = <String>{};

  /// Jours à recalculer au prochain appel (`forcer`), et la mise à jour en cours : un seul appel à la fois.
  final _aForcer = <String>{};
  Future<void>? _majEnCours;

  /// Le relevé était en cours à sa dernière notification : sa fin fait recalculer hier et aujourd'hui.
  bool _releveEnCours = false;

  /// Analyse des journaux en lot en cours : l'écran montre la progression, puis les totaux sont recalculés, relus et
  /// les cartes calculées une fois, à la fin.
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
    // Premier affichage, puis mise à jour des totaux en arrière-plan.
    _lire().whenComplete(() {
      if (mounted) _majTotaux();
    });
    _jours.addListener(_lire);
    _releve.addListener(_suivreReleve);
    _releve.lancer(const {}, 'Tous les comptes');
  }

  /// Fin d'un relevé : les jours d'hier et d'aujourd'hui sont recalculés (au cas où un déclencheur serait en retard),
  /// puis relus.
  void _suivreReleve() {
    final avant = _releveEnCours;
    _releveEnCours = _releve.enCours;
    if (avant && !_releveEnCours) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      _majTotaux([jourParis(now), jourParis(now - 86400)]);
    }
  }

  /// Lit les totaux de la période choisie (lecture ponctuelle, pas d'écoute) : à l'ouverture, au changement de période,
  /// à la fin d'une mise à jour qui a fait avancer la reprise, et par « Réessayer ». Rend la fin de la lecture la plus
  /// récente.
  Future<void> _lire() => _derniere = _lirePeriode(++_lecture, _jours.value);

  /// État de la reprise (`statsMeta/{uid}`, lisible par son seul propriétaire), puis documents du jour de la période, du
  /// plus récent au plus ancien, par pages de [_parPage] : chaque page est convertie (`StatsPeriode.ajouterJour`) avant
  /// la suivante, la mémoire ne garde jamais qu'une page de documents bruts. Plus aucune lecture de `fights` : une
  /// écoute puis une lecture de tous les combats de la période faisaient tuer l'app sur Android.
  Future<void> _lirePeriode(int lecture, int? jours) async {
    _enLecture.value = true;
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      final meta = await FirebaseFirestore.instance.doc('statsMeta/$uid').get();
      var q = mine('statsJours');
      if (jours != null) {
        q = q.where(
          'jour',
          isGreaterThanOrEqualTo: premierJour(DateTime.now(), jours),
        );
      }
      q = q.orderBy('jour', descending: true).limit(_parPage);
      final periode = StatsPeriode();
      String? dernier;
      while (true) {
        final page = await (dernier == null ? q : q.startAfter([dernier]))
            .get();
        if (!mounted) return;
        if (lecture != _lecture) return await _derniere;
        for (final d in page.docs) {
          periode.ajouterJour(d.data());
        }
        if (page.docs.length < _parPage) break;
        dernier = page.docs.last.data()['jour'] as String;
      }
      final r = meta.data()?['reprise'] as Map?;
      setState(() {
        _periode = periode;
        _erreurLecture = null;
        // Pas encore de reprise : la mise à jour lancée à l'ouverture la commence.
        _reprise = (
          enCours: r?['etat'] != 'faite',
          jours: (r?['jours'] as num?)?.toInt() ?? 0,
        );
      });
    } catch (e, s) {
      // Index en construction après un déploiement, réseau, droits, document illisible : l'écran montre l'erreur et
      // « Réessayer ».
      debugPrint('Lecture des totaux impossible : $e\n$s');
      if (!mounted) return;
      if (lecture != _lecture) return await _derniere;
      setState(() => _erreurLecture = e);
    } finally {
      if (mounted && lecture == _lecture) _enLecture.value = false;
    }
  }

  /// Relit les documents de [jours] qui sont dans la période affichée, un par un, et les remplace dans les totaux. Une
  /// lecture complète en cours, ou lancée entre-temps, rend ce travail inutile.
  Future<void> _relireJours(Iterable<String> jours) async {
    final periode = _periode;
    if (periode == null || _erreurLecture != null || _enLecture.value) {
      return _lire();
    }
    final lecture = _lecture;
    final n = _jours.value;
    final debut = n == null ? null : premierJour(DateTime.now(), n);
    final dans = [
      for (final j in jours)
        if (debut == null || j.compareTo(debut) >= 0) j,
    ];
    if (dans.isEmpty) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final docs = await Future.wait([
      for (final j in dans)
        FirebaseFirestore.instance.doc('statsJours/${uid}_$j').get(),
    ]);
    if (!mounted || lecture != _lecture) return;
    setState(() {
      for (final (i, d) in docs.indexed) {
        final data = d.data();
        data == null ? periode.retirerJour(dans[i]) : periode.ajouterJour(data);
      }
    });
  }

  /// Fait recalculer les totaux par le serveur (`refreshStats`), avec [forcer] en plus des jours marqués : enchaîne les
  /// appels tant qu'il en reste (`encore`), jamais deux à la fois, puis relit ce qui a changé. Une demande faite pendant
  /// une mise à jour s'y ajoute : la future rendue finit après ses jours. Ne lève pas : l'échec est dans [_avisMaj].
  Future<void> _majTotaux([Iterable<String> forcer = const []]) {
    _aForcer.addAll(forcer);
    return _majEnCours ??= _boucleMaj();
  }

  Future<void> _boucleMaj() async {
    _majActive.value = true;
    final avis = <String>[];
    void noter(String m) {
      if (_avisVus.add(m)) avis.add(m);
    }

    // Jours forcés de l'appel en cours : remis dans la file s'il échoue, pour « Réessayer ».
    var lot = <String>[];
    try {
      var appels = 0, attentes = 0;
      var abandon = false;
      while (mounted) {
        final refaits = <String>{};
        var repriseVue = false;
        while (mounted) {
          if (lot.isEmpty) {
            lot = (_aForcer.toList()..sort((a, b) => b.compareTo(a)))
                .take(_maxJoursForces)
                .toList();
            _aForcer.removeAll(lot);
          }
          final r = Map<String, dynamic>.from(
            await callServer('refreshStats', {
              'forcer': lot,
            }, const Duration(minutes: 6)) as Map,
          );
          if (!mounted) return;
          final reprise = (r['reprise'] as Map?) ?? const {};
          final jours = (reprise['jours'] as num?)?.toInt() ?? 0;
          if (reprise['etat'] == 'occupee') {
            // Un autre appel du même éleveur travaille (autre appareil, écran rouvert) : rappeler avec les mêmes jours.
            if (_reprise?.enCours ?? true) {
              setState(() => _reprise = (enCours: true, jours: jours));
            }
            if (++attentes > _maxAttentes) {
              noter(
                'Totaux en cours de calcul par un autre appel : rouvre l\'écran dans quelques minutes.',
              );
              _aForcer.addAll(lot);
              abandon = true;
              break;
            }
            await Future<void>.delayed(_attenteOccupe);
            continue;
          }
          appels++;
          lot = [];
          refaits.addAll(((r['refaits'] as List?) ?? const []).cast<String>());
          final enCours = reprise['etat'] != 'faite';
          repriseVue |= enCours || (_reprise?.enCours ?? true);
          setState(() => _reprise = (enCours: enCours, jours: jours));
          for (final e
              in ((r['erreurs'] as List?) ?? const []).whereType<Map>()) {
            noter('${e['erreur'] ?? 'Recalcul impossible.'}');
          }
          if (r['encore'] != true && _aForcer.isEmpty) break;
          if (appels >= _maxAppelsMaj) {
            noter(
              'Totaux pas tous recalculés : d\'autres appels restent à faire, rouvre l\'écran plus tard.',
            );
            abandon = true;
            break;
          }
        }
        if (!mounted) return;
        // Reprise vue en cours : beaucoup de jours écrits, tout est relu ; sinon les seuls jours recalculés.
        if (repriseVue) {
          await _lire();
        } else if (refaits.isNotEmpty) {
          await _relireJours(refaits);
        }
        // Jours demandés pendant la relecture : un tour de plus.
        if (abandon || _aForcer.isEmpty) break;
      }
    } on ServerException catch (e) {
      // Déjà journalisée par callServer.
      _aForcer.addAll(lot);
      noter('Mise à jour des totaux impossible. ${e.message}');
    } catch (e, s) {
      debugPrint('Mise à jour des totaux impossible : $e\n$s');
      _aForcer.addAll(lot);
      noter('Mise à jour des totaux impossible : $e');
    } finally {
      _majEnCours = null;
      if (mounted) {
        _majActive.value = false;
        _avisMaj.value = avis.isEmpty
            ? null
            : avis.length == 1
            ? avis.single
            : '${avis.first} (et ${avis.length - 1} autre${avis.length > 2 ? 's' : ''})';
      }
    }
  }

  /// Fin du lot : fait recalculer les jours des combats traités (les rapports sont écrits avant la réponse du serveur),
  /// relit les totaux, affiche les cartes, calculées une fois, et attend l'image suivante.
  Future<void> _finLot(List<int> traites) async {
    if (!mounted) return;
    await _majTotaux(_periode?.joursDe(traites) ?? const {});
    if (!mounted) return;
    _lot.value = false;
    await WidgetsBinding.instance.endOfFrame;
  }

  @override
  void dispose() {
    _releve.removeListener(_suivreReleve);
    _jours.removeListener(_lire);
    _enLecture.dispose();
    _majActive.dispose();
    _avisMaj.dispose();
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
    if (_erreurLecture != null) {
      return EtatErreur(
        'Lecture des totaux impossible.',
        detail: _erreurLecture,
        onRetry: () {
          setState(() {
            _essai++;
            _erreurLecture = null;
            _periode = null;
          });
          _lire().whenComplete(() {
            if (mounted) _majTotaux();
          });
        },
      );
    }
    final periode = _periode;
    if (periode == null) {
      return const EtatChargement(message: 'Chargement des totaux…');
    }
    final reprise = _reprise;
    final enReprise = reprise != null && reprise.enCours;
    // Période bornée sans combat : les filtres restent affichés, pour l'élargir.
    if (periode.vide && _jours.value == null && !enReprise) {
      return const EtatVide(
        'Aucun combat pour l\'instant : HQ range les combats toutes les deux heures, ou lance des combats depuis l\'app.',
      );
    }
    // Documents d'un autre schéma : ignorés, l'écran dit pourquoi.
    final ignores = periode.ignores.values;
    final plusRecents = ignores
        .where((s) => s is num && s > schemaStatsJours)
        .length;
    final anciens = ignores.length - plusRecents;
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
        // Seuls nos poireaux comptent : les coéquipiers d'autres fermiers sont aussi dans la composition.
        final parmi = (compte?.poireaux ?? nos).toSet();
        // Versions proposées : celles des combats des autres filtres (période comprise).
        final type = _type.value?.type;
        final versions = versionsPresentes(
          periode.groupes(type: type, leek: leek, parmi: parmi),
        );
        final version = versions
            .where((v) => v.cle == _version.value)
            .firstOrNull;
        final groupes = periode.groupes(
          type: type,
          leek: leek,
          parmi: parmi,
          version: version?.cle,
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
            // Écouté à part : le début et la fin d'une lecture ou d'une mise à jour ne recalculent pas les cartes.
            ListenableBuilder(
              listenable: Listenable.merge([_enLecture, _majActive, _avisMaj]),
              builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_enLecture.value || _majActive.value) ...[
                    Text(
                      _enLecture.value
                          ? 'Lecture des totaux de la période…'
                          : 'Mise à jour des totaux sur le serveur…',
                      style: petit,
                    ),
                    const SizedBox(height: 4),
                    const LinearProgressIndicator(),
                  ],
                  if (_avisMaj.value != null)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _avisMaj.value!,
                            style: petit?.copyWith(
                              color: LwColors.of(context).lossText,
                            ),
                          ),
                        ),
                        if (!_majActive.value)
                          TextButton(
                            onPressed: () {
                              _avisMaj.value = null;
                              _avisVus.clear();
                              _majTotaux();
                            },
                            child: const Text('Réessayer'),
                          ),
                      ],
                    ),
                ],
              ),
            ),
            if (plusRecents > 0)
              Text(
                '$plusRecents jour${plusRecents > 1 ? 's' : ''} de totaux à un format plus récent que cette app, '
                'non comptés : mets l\'app à jour.',
                style: petit,
              ),
            if (anciens > 0)
              Text(
                '$anciens jour${anciens > 1 ? 's' : ''} de totaux à un ancien format, non comptés : le serveur les '
                'recalcule, patiente.',
                style: petit,
              ),
          ],
        );
        return _Tableau(
          questions: _questions,
          lot: _lotApi,
          enLot: _lot.value,
          reprise: enReprise ? reprise.jours : null,
          fiches: fiches,
          groupes: groupes,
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
/// la progression, `fin` fait recalculer les jours des combats traités (ids), relit les totaux puis affiche les cartes.
class LotJournaux {
  const LotJournaux({required this.debut, required this.fin});
  final VoidCallback debut;
  final Future<void> Function(List<int> traites) fin;
}

class _Tableau extends StatelessWidget {
  const _Tableau({
    required this.questions,
    required this.lot,
    required this.enLot,
    required this.reprise,
    required this.fiches,
    required this.groupes,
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

  /// Reprise de l'historique en cours sur le serveur : jours parcourus ; les cartes partielles ne sont pas montrées.
  /// Null : totaux complets.
  final int? reprise;

  /// Nos poireaux (`leeks`), par nom.
  final Map<String, Map<String, dynamic>> fiches;

  /// Groupes des documents du jour retenus par les filtres.
  final List<GroupeStats> groupes;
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
      groupes: groupes,
      leek: leek,
      parmi: parmi,
      type: type,
      jours: jours,
      nomItem: (k) => itemLabel(catalog[k] as Map?, k),
    );
    final constats = _ConstatsClaude(
      scope: scope,
      filtres: filtresClaude,
      vide: groupes.isEmpty || reprise != null,
      resume: resume,
      aAnalyser: combatsAAnalyser(groupes),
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
              groupes,
              parmi: parmi,
            ).take(maxPoireauxFil).toList(),
      resume: resume,
      vide: groupes.isEmpty,
    );
    final ids = <String, int>{
      for (final e in fiches.entries)
        if (e.value['id'] is int) e.key: e.value['id'] as int,
    };
    final stats = leek == null ? null : fiches[leek]?['stats'] as Map?;
    List<String> suggestions() {
      try {
        return questionsSuggerees(
          groupes: groupes,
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
              : reprise != null
              ? <Widget>[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Column(
                      children: [
                        Text(
                          'Calcul des totaux en cours… $reprise jour${reprise! > 1 ? 's' : ''}',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 8),
                        const LinearProgressIndicator(),
                        const SizedBox(height: 8),
                        const Text(
                          'Le serveur range une fois tout l\'historique des combats, du plus récent au plus ancien. '
                          'Les cartes s\'afficheront à la fin, sur tous les combats.',
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ]
              : groupes.isEmpty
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
                  suggestions: groupes.isEmpty || enLot || reprise != null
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
      CarteProgression(groupes: groupes, leek: leek, tous: tous, parmi: parmi),
      CarteMontee(groupes: groupes, leek: leek, tous: tous, parmi: parmi),
      CarteVersions(groupes: groupes),
      CarteForts(groupes: groupes),
      CarteDefaites(groupes: groupes),
      CarteGaspillage(groupes: groupes, leek: leek),
      CarteEquipement(
        groupes: groupes,
        leek: leek,
        catalog: catalog,
        stats: stats,
      ),
    ];
    if (!wide) return c;
    // Deux colonnes indépendantes sous les cartes 1 et 2 (toute la largeur) : chaque carte se colle à celle du dessus,
    // sans trou. À gauche Versions et Gaspillage ; à droite Écart de talent, « Comment je perds ? » juste dessous,
    // puis Équipement.
    return [
      c[0],
      c[1],
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Column(children: [c[2], c[5]])),
          const SizedBox(width: 12),
          Expanded(child: Column(children: [c[3], c[4], c[6]])),
        ],
      ),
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

  /// Ids des combats déjà envoyés à l'analyse par le lot en cours : leurs jours sont recalculés à la fin du lot.
  var _traites = <int>[];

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
  /// fait recalculer leurs jours et relit les totaux à la fin du lot (`LotJournaux.fin`). Rend false si l'éleveur a arrêté : le décryptage est alors annulé. La
  /// boucle s'arrête : chaque appel retire de la file les combats traités, et un appel qui n'en traite aucun, ou qui
  /// atteint le plafond, l'arrête.
  Future<bool> _analyserJournaux(List<int> ids) async {
    final total = ids.length;
    var file = ids;
    var faits = 0, aJour = 0, indisponibles = 0, erreurs = 0;
    var plafond = false;
    _arret.value = false;
    _traites = [];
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
      _traites = ids.sublist(0, total - file.length);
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
          await widget.lot.fin(_traites);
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
            // Wrap : sur un écran étroit le bouton passe sous le titre au lieu de l'écraser.
            Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  date == null
                      ? 'Constats Claude'
                      : 'Constats Claude du ${date.day}/${date.month}',
                  style: theme.textTheme.titleMedium,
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
