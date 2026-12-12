import '../reglages/menu_compte.dart';
import '../../core/icones.dart';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/appel_claude.dart';
import '../../core/bulle.dart';
import '../../core/etats.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../combats/indicateurs.dart';
import '../equipe/poireau_page.dart';
import '../reglages/cle_claude_dialog.dart';
import 'stats_questions.dart';

/// Questions stratégiques à Claude depuis l'écran Statistiques : champ, questions suggérées, fil (panneau à droite sur
/// grand écran, page entière sur téléphone), fils précédents. Le serveur (`askStatsQuestion`) construit et fige les
/// données du fil à la première question ; chaque question est un appel facturé (poste `question-stats`), confirmé.
///
/// Fil dédié plutôt que celui des recommandations (`recommandations_poireau.dart`) : ce dernier lit `advice`, affiche
/// conseils, cibles vérifiées et achats, et mêle les anciennes recommandations à son historique. Seule la bulle
/// (`core/bulle.dart`) est partagée.

/// Périmètre des combats affichés : libellé, filtres, poireaux envoyés, résumé des cartes.
class Perimetre {
  const Perimetre({
    required this.scope,
    required this.filtres,
    required this.kind,
    required this.version,
    required this.leekNames,
    required this.resume,
    required this.vide,
  });

  /// Poireau, « Compte X » ou « Tous les poireaux », suivi de la version choisie.
  final String scope;

  /// `type` (tous, solo, fermier, équipe) et `periode` (« 30 jours », « tout »).
  final Map<String, String> filtres;

  /// Sorte de combat envoyée au serveur (`solo`, `farmer`, `team`) ; null : toutes.
  final String? kind;

  /// Commit de la version d'IA envoyé au serveur ; null : toutes.
  final String? version;

  /// Nos poireaux du périmètre envoyés au serveur ([maxPoireauxFil] au plus).
  final List<String> leekNames;
  final Map<String, Object?> Function() resume;

  /// Aucun combat dans les filtres.
  final bool vide;

  String get libelle => libellePerimetre(scope, filtres);

  bool meme(Perimetre o) =>
      scope == o.scope &&
      kind == o.kind &&
      version == o.version &&
      filtres['type'] == o.filtres['type'] &&
      filtres['periode'] == o.filtres['periode'];
}

/// État du fil en cours, gardé par l'écran Statistiques : question en saisie, fil ouvert, envoi, erreur.
class QuestionsStats extends ChangeNotifier {
  QuestionsStats() {
    _suivi = suivreAppelClaude('stats-new').listen(
      _marqueur,
      // Déjà journalisée par suivreAppelClaude ; le serveur refuse de toute façon un second premier appel.
      onError: (Object e) {
        erreur = 'Lecture de l\'appel en cours impossible : $e';
        notifyListeners();
      },
    );
  }

  late final StreamSubscription<AppelClaude?> _suivi;
  final question = TextEditingController();

  /// Première question d'un fil partie avant l'arrivée sur l'écran (marqueur `stats-new` du serveur) : à sa réponse, le
  /// fil attendu devient le fil ouvert, au lieu d'apparaître dans les fils précédents.
  AppelClaude? repris;

  /// Panneau du fil ouvert à droite (grand écran).
  final panneau = ValueNotifier(false);

  /// Fil ouvert ; null : la prochaine question ouvre un fil.
  String? threadId;

  /// Périmètre figé du fil ouvert.
  Perimetre? fige;
  int posees = 0;
  bool busy = false;

  /// Question partie, affichée pendant l'attente.
  String? enCours;
  String? erreur;

  void nouveauFil() {
    threadId = null;
    fige = null;
    posees = 0;
    erreur = null;
    enCours = null;
    notifyListeners();
  }

  /// Envoie la question du champ, après confirmation du coût. Le champ garde la question en cas d'erreur.
  Future<void> envoyer(BuildContext context, Perimetre courant) async {
    final q = question.text.trim();
    if (q.isEmpty || busy || repris != null || posees >= maxQuestionsFil) {
      return;
    }
    if (threadId == null && courant.vide) return;
    final p = fige ?? courant;
    final ok = await confirmerAppelClaude(
      context,
      title: 'Envoyer la question ?',
      body:
          'Question ${posees + 1} sur $maxQuestionsFil, quelques centimes. ${threadId == null ? 'Elle ouvre un fil sur « ${p.libelle} » : le serveur fige les données de ces combats pour tout le fil.' : 'Elle part avec les données figées du fil et les questions précédentes.'}',
      ok: 'Envoyer',
    );
    if (!ok) return;
    busy = true;
    enCours = q;
    erreur = null;
    notifyListeners();
    try {
      final r = await callServer('askStatsQuestion', {
        'question': q,
        if (threadId != null)
          'threadId': threadId
        else ...{
          'scope': p.scope,
          'filtres': p.filtres,
          'kind': ?p.kind,
          'version': ?p.version,
          'leekNames': p.leekNames,
          'series': p.resume(),
        },
      }, const Duration(minutes: 5));
      threadId = '${(r as Map)['threadId']}';
      posees = (r['questions'] as num?)?.toInt() ?? posees + 1;
      fige ??= p;
      question.clear();
    } on ServerException catch (e) {
      // Déjà journalisée par callServer.
      erreur = e.message;
    } catch (e, s) {
      // Résumé des cartes incalculable ou réponse inattendue : journalisé et affiché.
      debugPrint('Question à Claude impossible : $e\n$s');
      erreur = 'Question impossible à envoyer : $e';
    } finally {
      busy = false;
      enCours = null;
      notifyListeners();
    }
  }

  void _marqueur(AppelClaude? a) {
    // Notre propre envoi : `envoyer` reçoit la réponse.
    if (busy) return;
    if (a != null) {
      if (threadId == null && a.threadId != null) {
        repris = a;
        notifyListeners();
      }
      return;
    }
    final r = repris;
    if (r != null) _adopter(r);
  }

  /// Marqueur levé : le fil existe si la réponse est arrivée ; il devient le fil ouvert, avec son périmètre figé.
  Future<void> _adopter(AppelClaude r) async {
    try {
      // Requête plutôt que lecture directe : la règle `mine()` refuse la lecture d'un fil absent (réponse non arrivée).
      final q = await mine('statsThreads')
          .where(FieldPath.documentId, isEqualTo: r.threadId)
          .limit(1)
          .get();
      final d = q.docs.firstOrNull?.data();
      if (repris != r) return;
      if (d == null) {
        erreur =
            'La question « ${r.question ?? ''} » n\'a pas abouti : repose-la.';
      } else if (threadId == null) {
        threadId = r.threadId;
        posees = (d['questions'] as num?)?.toInt() ?? 1;
        fige = Perimetre(
          scope: '${d['scope'] ?? ''}',
          filtres: {
            for (final e in ((d['filtres'] as Map?) ?? const {}).entries)
              '${e.key}': '${e.value}',
          },
          kind: d['kind'] as String?,
          version: d['version'] as String?,
          leekNames: [
            for (final n in (d['leekNames'] as List?) ?? const []) '$n',
          ],
          // Fil déjà ouvert : ses données sont figées par le serveur, le résumé n'est plus envoyé.
          resume: () => const {},
          vide: false,
        );
      }
    } catch (e) {
      debugPrint('Fil ${r.threadId} illisible : $e');
      erreur = 'Lecture du fil impossible : $e';
    }
    repris = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _suivi.cancel();
    question.dispose();
    panneau.dispose();
    super.dispose();
  }
}

/// Bloc « Poser une question à Claude » sous les constats : questions suggérées, champ (masqué quand le panneau est
/// ouvert) et accès au fil. `ouvrir(envoyer)` ouvre le fil, et envoie la question du champ si `envoyer`.
class BlocQuestions extends StatelessWidget {
  const BlocQuestions({
    super.key,
    required this.ctrl,
    required this.courant,
    required this.suggestions,
    required this.ouvrir,
  });
  final QuestionsStats ctrl;
  final Perimetre courant;
  final List<String> suggestions;
  final void Function(bool envoyer) ouvrir;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([ctrl, ctrl.panneau]),
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Poser une question à Claude',
                  style: theme.textTheme.titleSmall,
                ),
              ),
              TextButton.icon(
                onPressed: () => ouvrir(false),
                icon: const Icon(Icons.forum_outlined),
                label: Text(
                  ctrl.threadId == null ? 'Ouvrir le fil' : 'Voir le fil',
                ),
              ),
            ],
          ),
          if (suggestions.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final s in suggestions)
                  ActionChip(
                    avatar: const Icon(Icons.help_outline, size: 18),
                    label: Text(s),
                    onPressed: () {
                      ctrl.question.text = s;
                      ouvrir(false);
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          if (ctrl.panneau.value)
            Text(
              'Le fil est ouvert dans le panneau à droite.',
              style: theme.textTheme.bodySmall,
            )
          else
            ChampQuestion(
              ctrl: ctrl,
              courant: courant,
              onEnvoyer: () => ouvrir(true),
            ),
        ],
      ),
    );
  }
}

/// Champ de question, ou ce qui l'empêche : pas de clé Claude, aucun combat, plafond du fil atteint.
class ChampQuestion extends StatelessWidget {
  const ChampQuestion({
    super.key,
    required this.ctrl,
    required this.courant,
    required this.onEnvoyer,
  });
  final QuestionsStats ctrl;
  final Perimetre courant;
  final VoidCallback onEnvoyer;

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    // Le flux est recréé à chaque rendu : redessiner (« Réessayer ») relance la lecture.
    return StatefulBuilder(
      builder: (context, redessiner) => StreamBuilder(
        stream: FirebaseFirestore.instance.doc('users/$uid').snapshots(),
        builder: (context, snap) {
          if (snap.hasError) {
            return EtatErreur(
              'Lecture de ta clé Claude impossible.',
              detail: snap.error,
              onRetry: () => redessiner(() {}),
            );
          }
          if (snap.hasData && snap.data!.data()?['claudeKeyHint'] == null) {
            return Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Ajoute ta clé Claude pour poser une question.'),
                FilledButton.tonalIcon(
                  onPressed: () => showCleClaudeDialog(context),
                  icon: const Icon(Icons.key),
                  label: const Text('Ajouter ma clé'),
                ),
              ],
            );
          }
          return ListenableBuilder(
            listenable: ctrl,
            builder: (context, _) {
              if (ctrl.posees >= maxQuestionsFil) {
                return Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text('$maxQuestionsFil questions posées sur ce fil.'),
                    FilledButton(
                      onPressed: ctrl.nouveauFil,
                      child: const Text('Nouveau fil'),
                    ),
                  ],
                );
              }
              final sansCombat = ctrl.threadId == null && courant.vide;
              final actif = !ctrl.busy && ctrl.repris == null && !sansCombat;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: ctrl.question,
                      enabled: actif,
                      minLines: 1,
                      maxLines: 5,
                      maxLength: maxLongueurQuestion,
                      decoration: InputDecoration(
                        labelText: 'Ta question sur ces combats',
                        helperText: sansCombat
                            ? 'Aucun combat dans ces filtres.'
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: actif ? onEnvoyer : null,
                    child: Text(
                      ctrl.busy
                          ? 'Envoi…'
                          : ctrl.repris != null
                          ? 'Claude travaille encore…'
                          : 'Envoyer',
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

/// Page entière du fil (téléphone).
class FilQuestionsPage extends StatelessWidget {
  const FilQuestionsPage({
    super.key,
    required this.ctrl,
    required this.courant,
    required this.ids,
  });
  final QuestionsStats ctrl;
  final Perimetre courant;
  final Map<String, int> ids;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Questions à Claude'),
      actions: const [MenuCompte()],
    ),
    body: FilQuestions(ctrl: ctrl, courant: courant, ids: ids),
  );
}

/// Fil de questions : périmètre figé, bandeau si les filtres ont changé, bulles, attente, erreur, champ, fils
/// précédents du même périmètre. `onFermer` : bouton de fermeture du panneau (grand écran).
class FilQuestions extends StatelessWidget {
  const FilQuestions({
    super.key,
    required this.ctrl,
    required this.courant,
    required this.ids,
    this.onFermer,
  });
  final QuestionsStats ctrl;
  final Perimetre courant;

  /// Id de chacun de nos poireaux, par nom (navigation vers sa fiche ou l'analyse de ses combats).
  final Map<String, int> ids;
  final VoidCallback? onFermer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final p = ctrl.fige ?? courant;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Questions à Claude',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (onFermer != null)
                  IconButton(
                    tooltip: 'Fermer le fil',
                    icon: const Icon(Icons.close),
                    onPressed: onFermer,
                  ),
              ],
            ),
            Text(
              '${p.libelle}${ctrl.threadId == null ? '' : ' · ${ctrl.posees} / $maxQuestionsFil questions'}',
              style: theme.textTheme.bodySmall,
            ),
            if (ctrl.fige != null && !ctrl.fige!.meme(courant)) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: lw.gold.withValues(alpha: 0.12),
                  border: Border.all(color: lw.gold.withValues(alpha: 0.5)),
                ),
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Filtres changés : ce fil porte sur ${ctrl.fige!.libelle}.',
                      style: theme.textTheme.bodySmall,
                    ),
                    TextButton(
                      onPressed: ctrl.nouveauFil,
                      child: const Text('Nouveau fil avec ces filtres'),
                    ),
                  ],
                ),
              ),
            ],
            if (ctrl.threadId != null)
              MessagesStats(
                id: ctrl.threadId!,
                scope: p.scope,
                leekNames: p.leekNames,
                ids: ids,
              )
            else if (!ctrl.busy && ctrl.repris == null && ctrl.erreur == null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'Pose ta question : le serveur fige les données de ces combats pour tout le fil '
                  '($maxQuestionsFil questions au plus).',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            if ((ctrl.busy && ctrl.enCours != null) || ctrl.repris != null) ...[
              Bulle(
                bot: false,
                child: SelectableText(
                  ctrl.busy ? ctrl.enCours! : ctrl.repris!.question ?? '',
                ),
              ),
              Bulle(
                bot: true,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      ctrl.busy
                          ? 'Claude réfléchit…'
                          : 'Claude travaille encore…',
                    ),
                  ],
                ),
              ),
            ],
            if (ctrl.erreur != null)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  border: Border.all(color: theme.colorScheme.error),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ctrl.erreur!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                    const SizedBox(height: 4),
                    OutlinedButton.icon(
                      onPressed: () => ctrl.envoyer(context, courant),
                      icon: const Icon(HqIcons.reessayer),
                      label: const Text('Réessayer'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            ChampQuestion(
              ctrl: ctrl,
              courant: courant,
              onEnvoyer: () => ctrl.envoyer(context, courant),
            ),
            FilsPrecedents(
              scope: courant.scope,
              sauf: ctrl.threadId ?? ctrl.repris?.threadId,
              ids: ids,
            ),
          ],
        );
      },
    );
  }
}

String _date(Object? t) {
  final d = (t as Timestamp?)?.toDate().toLocal();
  if (d == null) return '…';
  return '${d.day}/${d.month}/${d.year} ${d.hour}h${d.minute.toString().padLeft(2, '0')}';
}

/// Fils précédents du même périmètre, en lecture seule, le plus récent d'abord.
class FilsPrecedents extends StatelessWidget {
  const FilsPrecedents({
    super.key,
    required this.scope,
    required this.sauf,
    required this.ids,
  });
  final String scope;

  /// Fil ouvert, exclu de la liste.
  final String? sauf;
  final Map<String, int> ids;

  // Le flux est recréé à chaque rendu : redessiner (« Réessayer ») relance la lecture.
  @override
  Widget build(BuildContext context) => StatefulBuilder(
    builder: (context, redessiner) => StreamBuilder(
      // Pas de tri côté serveur (pas d'index composite) : peu de fils par périmètre.
      stream: mine('statsThreads').where('scope', isEqualTo: scope).snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return EtatErreur(
            'Lecture des fils précédents impossible.',
            detail: snap.error,
            onRetry: () => redessiner(() {}),
          );
        }
        int at(Map d) =>
            (d['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
        final fils = [...?snap.data?.docs.where((d) => d.id != sauf)]
          ..sort((a, b) => at(b.data()).compareTo(at(a.data())));
        if (fils.isEmpty) return const SizedBox.shrink();
        return ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(
            'Fils précédents (${fils.length})',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final f in fils)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('Fil du ${_date(f.data()['createdAt'])}'),
                subtitle: Text(
                  '${libellePerimetre(scope, (f.data()['filtres'] as Map?) ?? const {})} · '
                  '${f.data()['questions'] ?? 0} / ${f.data()['maxQuestions'] ?? maxQuestionsFil}',
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MessagesStats(
                    id: f.id,
                    scope: scope,
                    leekNames: [
                      for (final n
                          in (f.data()['leekNames'] as List?) ?? const [])
                        '$n',
                    ],
                    ids: ids,
                  ),
                ],
              ),
          ],
        );
      },
    ),
  );
}

/// Bulles d'un fil : questions à droite, réponses de Claude à gauche.
class MessagesStats extends StatefulWidget {
  const MessagesStats({
    super.key,
    required this.id,
    required this.scope,
    required this.leekNames,
    required this.ids,
  });
  final String id;
  final String scope;
  final List<String> leekNames;
  final Map<String, int> ids;

  @override
  State<MessagesStats> createState() => _MessagesStatsState();
}

class _MessagesStatsState extends State<MessagesStats> {
  int _essai = 0;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    key: ValueKey(_essai),
    stream: FirebaseFirestore.instance
        .collection('statsThreads/${widget.id}/messages')
        .orderBy('seq')
        .snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur(
          'Lecture du fil impossible.',
          detail: snap.error,
          onRetry: () => setState(() => _essai++),
        );
      }
      if (!snap.hasData) return const EtatChargement();
      // Poireau seul : le périmètre porte son nom (sinon « Compte X » ou « Tous les poireaux »).
      final seul =
          widget.leekNames.length == 1 && widget.leekNames.first == widget.scope
          ? widget.scope
          : null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final m in snap.data!.docs.map((d) => d.data()))
            if (m['kind'] == 'question')
              Bulle(bot: false, child: SelectableText('${m['text'] ?? ''}'))
            else if (m['kind'] == 'reponse')
              Bulle(
                bot: true,
                child: _Reponse(
                  reponseDe(m),
                  tronquee: m['truncated'] == true,
                  seul: seul,
                  leekNames: widget.leekNames,
                  ids: widget.ids,
                ),
              ),
        ],
      );
    },
  );
}

/// Réponse de Claude : verdict, réponse, faits chiffrés, limites repliées, suites proposées.
class _Reponse extends StatelessWidget {
  const _Reponse(
    this.r, {
    required this.tronquee,
    required this.seul,
    required this.leekNames,
    required this.ids,
  });
  final ReponseStats r;
  final bool tronquee;

  /// Poireau du périmètre s'il est seul : « Voir l'équipement » n'apparaît qu'alors.
  final String? seul;
  final List<String> leekNames;
  final Map<String, int> ids;

  void _ticket(BuildContext context, SuiteStats s) {
    final messenger = ScaffoldMessenger.of(context);
    Clipboard.setData(
      ClipboardData(
        text: [s.libelle, s.detail].where((x) => x.isNotEmpty).join('\n\n'),
      ),
    ).then(
      (_) => messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'HQ n\'a pas d\'écran de ticket libre : texte du ticket copié. Colle-le dans un ticket du dépôt d\'IA.',
          ),
        ),
      ),
      onError: (Object e) {
        debugPrint('Copie du ticket impossible : $e');
        messenger.showSnackBar(
          SnackBar(content: Text('Copie impossible : $e')),
        );
      },
    );
  }

  void _fiche(BuildContext context, String leek) {
    final id = ids[leek];
    if (id == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$leek introuvable : lance une synchro.')),
      );
      return;
    }
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => PoireauPage(leekId: id)));
  }

  Future<void> _analyse(BuildContext context) async {
    final connus = [
      for (final n in leekNames)
        if (ids[n] != null) n,
    ];
    if (connus.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Poireaux introuvables : lance une synchro.'),
        ),
      );
      return;
    }
    final leek = connus.length == 1
        ? connus.first
        : await showDialog<String>(
            context: context,
            builder: (c) => SimpleDialog(
              title: const Text('Analyser les combats de…'),
              children: [
                for (final n in connus)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, n),
                    child: Text(n),
                  ),
              ],
            ),
          );
    if (leek == null || !context.mounted) return;
    ouvrirAnalyse(context, leekId: ids[leek]!, leekName: leek);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final (label, color) = switch (r.verdict) {
      'oui' => ('Oui', lw.winText),
      'non' => ('Non', theme.colorScheme.error),
      'ca-depend' => ('Ça dépend', lw.gold),
      _ => ('Données insuffisantes', theme.colorScheme.onSurfaceVariant),
    };
    final suites = [
      for (final s in r.suites)
        if (s.type != 'equipement' || seul != null) s,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Pastille(label, color: color),
        const SizedBox(height: 6),
        SelectableText(r.reponse),
        if (r.faits.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text('Faits', style: TextStyle(fontWeight: FontWeight.bold)),
          for (final f in r.faits)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: SelectableText.rich(
                TextSpan(
                  children: [
                    if (f.chiffre.isNotEmpty)
                      TextSpan(
                        text: '${f.chiffre} ',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    TextSpan(text: f.texte),
                    if (f.n != null)
                      TextSpan(
                        text: ' (n = ${f.n})',
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
        if (r.limites.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              'Limites (${r.limites.length})',
              style: theme.textTheme.bodyMedium,
            ),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final l in r.limites)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('• $l'),
                ),
            ],
          ),
        for (final s in suites)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (s.detail.isNotEmpty)
                  Text(s.detail, style: theme.textTheme.bodySmall),
                const SizedBox(height: 4),
                Tooltip(
                  message: s.libelle,
                  child: switch (s.type) {
                    'ticket-ia' => OutlinedButton.icon(
                      onPressed: () => _ticket(context, s),
                      icon: const Icon(Icons.content_copy),
                      label: const Text('Copier le texte du ticket'),
                    ),
                    'equipement' => OutlinedButton.icon(
                      onPressed: () => _fiche(context, seul!),
                      icon: const Icon(Icons.shield_outlined),
                      label: const Text('Voir l\'équipement'),
                    ),
                    _ => OutlinedButton.icon(
                      onPressed: () => _analyse(context),
                      icon: const Icon(HqIcons.bilanCombats),
                      label: const Text('Analyser des combats'),
                    ),
                  },
                ),
              ],
            ),
          ),
        if (tronquee)
          Text(
            'Réponse tronquée.',
            style: TextStyle(color: theme.colorScheme.error),
          ),
      ],
    );
  }
}
