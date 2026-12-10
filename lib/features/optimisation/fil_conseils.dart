import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/appel_claude.dart';
import '../../core/bulle.dart';
import '../../core/etats.dart';
import '../../core/server.dart';
import '../reglages/cle_claude_dialog.dart';
import 'chiffres.dart';
import 'cible_conseil.dart';
import 'conseil_chiffres.dart';

/// Date d'un fil (`createdAt`), « … » tant que le serveur ne l'a pas posée.
String dateDe(Object? t) =>
    dateFil(t is Timestamp ? t.toDate().toLocal() : null, DateTime.now());

/// Un fil : en tête, ce sur quoi reposent les conseils (replié) ; bulles du bot à gauche, questions de l'éleveur à
/// droite ; champ de question si le fil est ouvert.
class FilConseils extends StatefulWidget {
  const FilConseils({
    super.key,
    required this.id,
    required this.data,
    required this.readOnly,
    this.farmerId,
  });
  final String id;
  final Map<String, dynamic> data;
  final bool readOnly;

  /// Compte du poireau : bouton « Acheter » sur une arme ou une puce à acheter (fil actif seulement).
  final int? farmerId;

  @override
  State<FilConseils> createState() => _FilConseilsState();
}

class _FilConseilsState extends State<FilConseils> {
  static const _maxQuestion = 1000;
  final _question = TextEditingController();
  final _busy = ValueNotifier(false);
  int _essai = 0;

  @override
  void dispose() {
    _question.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final q = _question.text.trim();
    if (q.isEmpty) return;
    final ok = await confirmerAppelClaude(
      context,
      title: 'Envoyer la question ?',
      body: 'La question part à Claude avec les données du fil et tout le fil.',
      ok: 'Envoyer',
    );
    if (!ok || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    _busy.value = true;
    try {
      final r = await callServer('askAdvice', {
        'adviceId': widget.id,
        'question': q,
      }, const Duration(minutes: 5));
      _question.clear();
      if (r['targetError'] is String) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Conseil de la réponse écarté par HQ : ${raisonLisible(r['targetError'] as String)}',
            ),
          ),
        );
      }
    } on ServerException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final d = widget.data;
    final asked = (d['questions'] as num?)?.toInt() ?? 0;
    final max = (d['maxQuestions'] as num?)?.toInt() ?? 15;
    final notes = ((d['notes'] as List?) ?? const []).whereType<String>();
    // Conseil de profil du premier appel ; son retrait est déjà dans les notes du fil.
    final profil = lireProfil(d['profil']) == null
        ? null
        : Bulle(
            bot: true,
            child: ProfilConseilVue(
              profil: d['profil'],
              erreur: null,
              actif: !widget.readOnly,
              adviceId: widget.id,
              ticket: d['profilTicket'],
            ),
          );
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Fil du ${dateDe(d['createdAt'])} · $asked / $max questions',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          for (final n in notes)
            Text(
              n,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          if (d['truncated'] == true)
            Text(
              'Réponse de Claude tronquée.',
              style: TextStyle(color: scheme.error),
            ),
          SurQuoiRepose(d['dossier']),
          StreamBuilder(
            key: ValueKey(_essai),
            stream: FirebaseFirestore.instance
                .collection('advice/${widget.id}/messages')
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
              final docs = snap.data!.docs;
              final msgs = docs.map((m) => m.data()).toList();
              // Le conseil de profil suit les conseils du premier appel, avant les questions.
              final apres = msgs.lastIndexWhere(
                (m) => m['kind'] == 'recommandation',
              );
              Widget message(int i) => _Message(
                msgs[i],
                adviceId: widget.id,
                messageId: docs[i].id,
                leekId: (d['leekId'] as num?)?.toInt(),
                farmerId: widget.readOnly ? null : widget.farmerId,
              );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (msgs.isEmpty && profil == null)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('Claude n\'a proposé aucun conseil.'),
                    ),
                  if (apres < 0) ?profil,
                  for (var i = 0; i < msgs.length; i++) ...[
                    message(i),
                    if (i == apres) ?profil,
                  ],
                ],
              );
            },
          ),
          if (!widget.readOnly)
            asked >= max
                ? Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      '$max questions posées : relance « Recommandations » pour ouvrir un autre fil.',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.only(top: 8),
                    // Question envoyée avant l'arrivée sur l'écran (marqueur du serveur) : envoi bloqué jusqu'à la réponse.
                    child: SuiviAppelClaude(
                      cle: 'advice-${widget.id}',
                      builder: (_, appel) => ValueListenableBuilder(
                        valueListenable: _busy,
                        builder: (_, busy, _) => Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _question,
                                enabled: !busy && appel == null,
                                minLines: 1,
                                maxLines: 5,
                                maxLength: _maxQuestion,
                                decoration: InputDecoration(
                                  labelText: 'Ta question',
                                  helperText: !busy && appel != null
                                      ? 'Claude travaille encore sur la question précédente.'
                                      : null,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: busy || appel != null ? null : _send,
                              child: Text(
                                busy
                                    ? 'Envoi…'
                                    : appel != null
                                    ? 'Claude travaille encore…'
                                    : 'Envoyer',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
        ],
      ),
    );
  }
}

/// Bulle d'un message du fil, selon son rôle et son genre.
class _Message extends StatelessWidget {
  const _Message(
    this.m, {
    required this.adviceId,
    required this.messageId,
    this.leekId,
    this.farmerId,
  });
  final Map<String, dynamic> m;
  final String adviceId;
  final String messageId;
  final int? leekId;
  final int? farmerId;

  static const _types = {'capital': 'Capital', 'arme': 'Arme', 'puce': 'Puce'};

  @override
  Widget build(BuildContext context) {
    final bot = m['role'] == 'bot';
    final kind = m['kind'];
    final type = _types[m['type']];
    final ecarte = m['targetError'] != null;
    return Bulle(
      bot: bot,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (kind == 'recommandation' && ecarte)
            _Ecarte(m)
          else if (kind == 'recommandation') ...[
            Text(
              '${type == null ? '' : '$type · '}${m['title'] ?? ''}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            ConseilTexte(
              facts: m['facts'],
              hypothesis: m['hypothesis'],
              action: m['action'],
            ),
          ] else
            SelectableText(m['text'] as String? ?? ''),
          if (!ecarte)
            ChiffresConseil(m['chiffres'], raison: m['chiffresRaison']),
          if (m['target'] is Map && !ecarte)
            CibleConseil(
              Map<String, dynamic>.from(m['target']),
              leekId: leekId,
              farmerId: farmerId,
            ),
          if (ecarte && kind != 'recommandation') _mention(context, m),
          if (kind == 'reponse')
            ProfilConseilVue(
              profil: m['profil'],
              erreur: m['profilErreur'],
              actif: farmerId != null,
              adviceId: adviceId,
              messageId: messageId,
              ticket: m['profilTicket'],
            ),
          if (m['truncated'] == true)
            Text(
              'Réponse tronquée.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    );
  }
}

/// « Conseil écarté par HQ : raison », sobre.
Widget _mention(BuildContext context, Map<String, dynamic> m) => Padding(
  padding: const EdgeInsets.only(top: 6),
  child: Text(
    'Conseil écarté par HQ : ${raisonLisible('${m['targetError']}')}',
    style: Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
  ),
);

/// Faits, hypothèse et action d'un conseil.
class ConseilTexte extends StatelessWidget {
  const ConseilTexte({super.key, this.facts, this.hypothesis, this.action});
  final Object? facts;
  final Object? hypothesis;
  final Object? action;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final (label, value) in [
        ('Faits', facts),
        ('Hypothèse', hypothesis),
        ('Action', action),
      ])
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: SelectableText.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '$label. ',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(text: '${value ?? ''}'),
              ],
            ),
          ),
        ),
    ],
  );
}

/// Conseil écarté (cible refusée ou contrôle d'ensemble du serveur) : titre et mention de la raison, puis le texte de
/// Claude en couleur atténuée ; ni chiffres ni bouton d'achat ou d'équipement.
class _Ecarte extends StatelessWidget {
  const _Ecarte(this.m);
  final Map<String, dynamic> m;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return DefaultTextStyle.merge(
      style: TextStyle(color: muted),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${m['title'] ?? ''}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          _mention(context, m),
          const SizedBox(height: 4),
          ConseilTexte(
            facts: m['facts'],
            hypothesis: m['hypothesis'],
            action: m['action'],
          ),
        ],
      ),
    );
  }
}
