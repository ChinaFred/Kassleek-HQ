import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../reglages/cle_claude_dialog.dart';
import '../reglages/menu_compte.dart';
import 'questions_claude.dart';
import 'stats.dart';
import 'stats_cartes.dart';
import 'stats_questions.dart';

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
  final _type = ValueNotifier<int>(0); // solo par défaut
  final _jours = ValueNotifier<int?>(30); // null = tout
  final _version = ValueNotifier<int?>(null); // null = toutes les versions

  /// Fil de questions à Claude en cours : gardé quand les filtres changent.
  final _questions = QuestionsStats();

  /// Incrémenté par « Réessayer » : recrée le flux Firestore après une erreur.
  int _essai = 0;

  @override
  void dispose() {
    _leek.dispose();
    _compte.dispose();
    _type.dispose();
    _jours.dispose();
    _version.dispose();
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
    return StreamBuilder(
      key: ValueKey(_essai),
      stream: mine('fights').where('status', isEqualTo: 'done').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return EtatErreur(
            'Lecture des combats impossible.',
            detail: snap.error,
            onRetry: () => setState(() => _essai++),
          );
        }
        if (!snap.hasData) {
          return const EtatChargement(message: 'Chargement des combats…');
        }
        // Combats de test (contexte 0) exclus.
        final all = snap.data!.docs
            .map((d) => d.data())
            .where((f) => f['context'] != 0)
            .toList();
        if (all.isEmpty) {
          return const EtatVide(
            'Aucun combat pour l\'instant : HQ range les combats toutes les deux heures, ou lance des combats depuis l\'app.',
          );
        }
        return ListenableBuilder(
          listenable: Listenable.merge([
            _leek,
            _compte,
            _type,
            _jours,
            _version,
            catalog,
          ]),
          builder: (context, _) {
            final leek = nos.contains(_leek.value) ? _leek.value : null;
            final compte = comptes
                .where((c) => c.id == _compte.value)
                .firstOrNull;
            // Seuls nos poireaux comptent : les coéquipiers d'autres fermiers sont aussi dans `us`.
            final parmi = (compte?.poireaux ?? nos).toSet();
            // Versions proposées : celles des combats des autres filtres (période comprise).
            final versions = versionsPresentes(
              filtrer(
                all,
                type: _type.value,
                jours: _jours.value,
                leek: leek,
                parmi: parmi,
                now: DateTime.now(),
              ),
            );
            final version = versions.any((v) => v.$1 == _version.value)
                ? _version.value
                : null;
            final fights = filtrer(
              all,
              type: _type.value,
              jours: _jours.value,
              leek: leek,
              parmi: parmi,
              version: version,
              now: DateTime.now(),
            );
            final base =
                leek ??
                (compte == null ? 'Tous les poireaux' : 'Compte ${compte.nom}');
            return _Tableau(
              questions: _questions,
              fiches: fiches,
              fights: fights,
              tous: nos,
              parmi: parmi,
              leek: leek,
              scope: version == null ? base : '$base · version $version',
              type: _type.value,
              jours: _jours.value,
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
                version: version,
                onType: (v) => _type.value = v,
                onJours: (v) => _jours.value = v,
                onVersion: (v) => _version.value = v,
              ),
            );
          },
        );
      },
    );
  }
}

/// Filtres fixes : poireau (puces), type (Solo / Fermier / Équipe), période (30 j / 90 j / Tout), version d'IA.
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
  final int type;
  final int? jours;
  final ValueChanged<String?> onLeek;
  final ValueChanged<int> onType;
  final ValueChanged<int?> onJours;

  /// Versions des combats retenus par les autres filtres (numéro, nombre de combats), la plus récente d'abord.
  final List<(int, int)> versions;
  final int? version;
  final ValueChanged<int?> onVersion;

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
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 0, label: Text('Solo')),
                ButtonSegment(value: 1, label: Text('Fermier')),
                ButtonSegment(value: 2, label: Text('Équipe')),
              ],
              selected: {type},
              onSelectionChanged: (s) => onType(s.first),
            ),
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
              DropdownButton<int?>(
                value: version,
                hint: const Text('Toutes les versions'),
                onChanged: onVersion,
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('Toutes les versions'),
                  ),
                  for (final (v, n) in versions)
                    DropdownMenuItem<int?>(
                      value: v,
                      child: Text('Version $v · $n combat${n > 1 ? 's' : ''}'),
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
class _Tableau extends StatelessWidget {
  const _Tableau({
    required this.questions,
    required this.fiches,
    required this.fights,
    required this.tous,
    required this.parmi,
    required this.leek,
    required this.scope,
    required this.type,
    required this.jours,
    required this.catalog,
    required this.filtres,
  });
  final QuestionsStats questions;

  /// Nos poireaux (`leeks`), par nom.
  final Map<String, Map<String, dynamic>> fiches;
  final List<Map<String, dynamic>> fights;
  final List<String> tous;
  final Set<String> parmi;
  final String? leek;

  /// Libellé de la sélection : poireau, « Compte X » ou « Tous les poireaux ».
  final String scope;
  final int type;
  final int? jours;
  final Map<String, dynamic> catalog;
  final Widget filtres;

  @override
  Widget build(BuildContext context) {
    final filtresClaude = {
      'type': typesCombat[type]!,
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
    );
    final courant = Perimetre(
      scope: scope,
      filtres: filtresClaude,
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
          final cartes = fights.isEmpty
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
                const SizedBox(height: 12),
                constats,
                const SizedBox(height: 12),
                BlocQuestions(
                  ctrl: questions,
                  courant: courant,
                  suggestions: fights.isEmpty ? const [] : suggestions(),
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

/// « Constats Claude » : dernier décryptage du périmètre (poireau ou « Tous les poireaux ») et bouton « Décrypter
/// avec Claude ». Un appel par clic, après confirmation du coût.
class _ConstatsClaude extends StatefulWidget {
  const _ConstatsClaude({
    required this.scope,
    required this.filtres,
    required this.resume,
    required this.vide,
  });

  final String scope;
  final Map<String, Object?> filtres;
  final Map<String, Object?> Function() resume;

  /// Aucun combat dans les filtres : rien à décrypter.
  final bool vide;

  @override
  State<_ConstatsClaude> createState() => _ConstatsClaudeState();
}

class _ConstatsClaudeState extends State<_ConstatsClaude> {
  final _busy = ValueNotifier(false);

  @override
  void dispose() {
    _busy.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final ok = await confirmerAppelClaude(
      context,
      title: 'Décrypter avec Claude ?',
      body:
          'Envoie le résumé des 7 cartes de « ${widget.scope} » (${widget.filtres['type']}, '
          '${widget.filtres['periode']}) à Claude (quelques centimes). Il en tire 3 constats au plus.',
      ok: 'Décrypter',
    );
    if (!ok || !mounted) return;
    _busy.value = true;
    try {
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
      // Résumé des cartes incalculable : journalisé et affiché.
      debugPrint('Résumé pour Claude impossible : $e\n$s');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Résumé des statistiques incalculable.'),
          ),
        );
      }
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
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
        final last = docs.firstOrNull;
        final date = (last?['createdAt'] as Timestamp?)?.toDate().toLocal();
        final constats = constatsDe(last);
        final f = last?['filters'] as Map?;
        final Widget corps;
        if (snap.hasError) {
          corps = EtatErreur(
            'Lecture des décryptages impossible.',
            detail: snap.error,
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
                ValueListenableBuilder(
                  valueListenable: _busy,
                  builder: (_, busy, _) => FilledButton.tonalIcon(
                    onPressed: busy || widget.vide ? null : _run,
                    icon: busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_awesome),
                    label: Text(busy ? 'Analyse…' : 'Décrypter avec Claude'),
                  ),
                ),
              ],
            ),
            if (constats != null && constats.isNotEmpty && f != null)
              Text(
                'Sur les combats ${f['type'] ?? '?'}, ${f['periode'] ?? '?'}.',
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
            Row(
              children: [
                Pastille(label, color: color),
                const Spacer(),
                if (c.cible != 'aucune')
                  Icon(
                    c.cible == 'equipement'
                        ? Icons.shield_outlined
                        : Icons.timeline,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
              ],
            ),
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
