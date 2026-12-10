import '../../core/icones.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/bulle.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../combats/releve.dart';
import '../equipe/achat.dart';
import '../equipe/equiper.dart';
import '../equipe/poireau_page.dart';
import '../reglages/cle_claude_dialog.dart';
import '../reglages/menu_compte.dart';

/// Bouton « Recommandations » de la fiche du poireau et ses fils (J9). Chaque clic ouvre un fil `advice/{id}` :
/// les conseils (capital, arme, puce, 3 au plus) sont les premières bulles du bot, puis l'éleveur pose ses questions.
/// Le dernier fil est ouvert ; les précédents et les recommandations d'avant J9 sont en lecture seule. Rien n'est
/// appliqué sans geste de l'éleveur : acheter, équiper (confirmés) ou préparer le capital (validé sur la fiche).
class RecommandationsPoireau extends StatefulWidget {
  const RecommandationsPoireau({super.key, required this.leek});
  final Map<String, dynamic> leek;

  @override
  State<RecommandationsPoireau> createState() => _RecommandationsPoireauState();
}

class _RecommandationsPoireauState extends State<RecommandationsPoireau> {
  final _busy = ValueNotifier(false);
  int _essai = 0;

  /// Relevé des combats fait après la confirmation, avant l'appel à Claude.
  final _releve = Releve();

  int get _leekId => widget.leek['id'] as int;

  @override
  void dispose() {
    _releve.dispose();
    _busy.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    final ok = await confirmerAppelClaude(
      context,
      title: 'Recommandations pour ${widget.leek['name']} ?',
      body:
          'Envoie à Claude le profil, l\'équipement, l\'inventaire du compte, le catalogue accessible à son niveau '
          'et les indicateurs des 50 derniers combats de la dernière version. Au plus 3 conseils (capital, arme, '
          'puce), vérifiés par le serveur. Rien n\'est appliqué.',
      ok: 'Demander',
    );
    if (!ok || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    _busy.value = true;
    try {
      // Derniers combats relevés d'abord ; un échec est affiché par le bandeau, les conseils portent alors sur ceux rangés.
      await _releve.lancer({'leekId': _leekId});
      if (!mounted) return;
      final r = await callServer('adviseLeek', {
        'leekId': _leekId,
        'skipSync': true,
      }, const Duration(minutes: 5));
      final rejected = (r['rejected'] as List?)?.length ?? 0;
      if (rejected > 0) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '$rejected cible(s) refusée(s) par le serveur : la raison est dans la bulle.',
            ),
          ),
        );
      }
    } on ServerException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bouton = Align(
      alignment: Alignment.centerLeft,
      child: ListenableBuilder(
        listenable: Listenable.merge([_busy, _releve]),
        builder: (_, _) => FilledButton.tonalIcon(
          onPressed: _busy.value ? null : _ask,
          icon: _busy.value
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(HqIcons.claude),
          label: Text(
            !_busy.value
                ? 'Demander des recommandations à Claude'
                : _releve.enCours
                ? 'Relevé des combats…'
                : 'Claude réfléchit…',
          ),
        ),
      ),
    );
    return StreamBuilder(
      key: ValueKey(_essai),
      // Pas de tri côté serveur (pas d'index composite) : peu de fils par poireau.
      stream: mine('advice').where('leekId', isEqualTo: _leekId).snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return EtatErreur(
            'Lecture des recommandations impossible.',
            detail: snap.error,
            onRetry: () => setState(() => _essai++),
          );
        }
        if (!snap.hasData) return const EtatChargement();
        final fils = [...snap.data!.docs]
          ..sort((a, b) => _millis(b.data()).compareTo(_millis(a.data())));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (fils.isEmpty)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'Aucune recommandation pour l\'instant : Claude propose jusqu\'à 3 conseils (1 appel facturé).',
                ),
              ),
            bouton,
            BandeauReleve(releve: _releve),
            if (fils.isNotEmpty)
              _Fil(
                key: ValueKey(fils.first.id),
                id: fils.first.id,
                data: fils.first.data(),
                readOnly: false,
                farmerId: widget.leek['farmerId'] as int?,
              ),
            _Historique(leekId: _leekId, fils: fils.skip(1).toList()),
          ],
        );
      },
    );
  }
}

/// Page « Recommandations » ouverte depuis la fiche du poireau.
class RecommandationsPage extends StatelessWidget {
  const RecommandationsPage({super.key, required this.leek});
  final Map<String, dynamic> leek;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Recommandations · ${leek['name']}'),
          Text(
            '${leek['farmerName']}${leek['teamName'] == null ? '' : ' · équipe ${leek['teamName']}'}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: const [MenuCompte()],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: largeurLectureMax),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _EquipementActuel(leekId: leek['id'] as int),
                const SizedBox(height: 16),
                RecommandationsPoireau(leek: leek),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/// Équipement actuel du poireau, en lecture : vignettes des armes et des puces, capital libre.
class _EquipementActuel extends StatelessWidget {
  const _EquipementActuel({required this.leekId});
  final int leekId;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: FirebaseFirestore.instance.doc('leeks/$leekId').snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur(
          'Lecture de l\'équipement impossible.',
          detail: snap.error,
        );
      }
      final l = snap.data?.data();
      if (l == null) return const SizedBox.shrink();
      return ValueListenableBuilder(
        valueListenable: catalog,
        builder: (context, cat, _) {
          Widget vignette(String kind, Map it) {
            final info = cat['${kind}_${it['template']}'] as Map?;
            return Tooltip(
              message: itemLabel(info, it['template']),
              child: ItemImage(
                kind: kind,
                name: info?['name'] as String? ?? '#${it['template']}',
                size: 32,
              ),
            );
          }

          return Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Équipement actuel',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              for (final it in (l['weapons'] as List? ?? const []))
                vignette('weapon', it as Map),
              for (final it in (l['chips'] as List? ?? const []))
                vignette('chip', it as Map),
              CapitalPastille(l['capital']),
            ],
          );
        },
      );
    },
  );
}

/// Résumé du dernier fil pour la fiche du poireau : date et titres des conseils, sinon le texte fixe.
class ResumeRecommandations extends StatelessWidget {
  const ResumeRecommandations({super.key, required this.leekId});
  final int leekId;

  static const _fixe = 'Conseils de Claude : équipement et capital';

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: mine('advice').where('leekId', isEqualTo: leekId).snapshots(),
    builder: (context, snap) {
      if (snap.hasError) return _erreur(context, snap.error);
      final fils = [...?snap.data?.docs]
        ..sort((a, b) => _millis(b.data()).compareTo(_millis(a.data())));
      if (fils.isEmpty) return const Text(_fixe);
      final d = (fils.first.data()['createdAt'] as Timestamp?)
          ?.toDate()
          .toLocal();
      return StreamBuilder(
        stream: FirebaseFirestore.instance
            .collection('advice/${fils.first.id}/messages')
            .orderBy('seq')
            .snapshots(),
        builder: (context, mSnap) {
          if (mSnap.hasError) return _erreur(context, mSnap.error);
          final titres = [
            for (final m in [...?mSnap.data?.docs])
              if (m.data()['kind'] == 'recommandation' &&
                  '${m.data()['title'] ?? ''}'.isNotEmpty)
                '${m.data()['title']}',
          ];
          if (titres.isEmpty) return const Text(_fixe);
          return Text(
            '${d == null ? 'Dernier fil' : 'Fil du ${d.day}/${d.month}'} · ${titres.join(' · ')}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          );
        },
      );
    },
  );

  Widget _erreur(BuildContext context, Object? e) {
    debugPrint('Résumé des recommandations illisible : $e');
    return Text(
      'Résumé illisible : ouvre la page pour le détail.',
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    );
  }
}

int _millis(Map<String, dynamic> d) =>
    (d['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 8640000000000000;

String _date(Object? t) {
  final d = (t as Timestamp?)?.toDate().toLocal();
  if (d == null) return '…';
  return '${d.day}/${d.month}/${d.year} ${d.hour}h${d.minute.toString().padLeft(2, '0')}';
}

/// Fils précédents (lecture seule) et recommandations d'avant J9, par date, la plus récente d'abord.
class _Historique extends StatelessWidget {
  const _Historique({required this.leekId, required this.fils});

  static const _kinds = {
    'equipement': 'équipement',
    'profil': 'profil',
    'config': 'configuration IA',
    'speech': 'répliques',
  };
  static const _status = {
    'proposee': 'non décidée',
    'issue-en-cours': 'ticket en cours',
    'issue': 'ticket créé',
    'appliquee': 'appliquée',
    'rejetee': 'rejetée',
  };
  final int leekId;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> fils;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      stream: mine('recommendations')
          .where('leekId', isEqualTo: leekId)
          .snapshots(),
      builder: (context, snap) {
        final anciennes = [...?snap.data?.docs.map((d) => d.data())]
          ..sort((a, b) => _millis(b).compareTo(_millis(a)));
        if (fils.isEmpty && anciennes.isEmpty && !snap.hasError) {
          return const SizedBox.shrink();
        }
        return ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(
            'Historique (${fils.length + anciennes.length})',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (snap.hasError)
              EtatErreur(
                'Lecture des anciennes recommandations impossible.',
                detail: snap.error,
              ),
            for (final f in fils)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('Fil du ${_date(f.data()['createdAt'])}'),
                subtitle: Text('${f.data()['questions'] ?? 0} question(s)'),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [_Fil(id: f.id, data: f.data(), readOnly: true)],
              ),
            for (final r in anciennes)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(r['title'] as String? ?? ''),
                subtitle: Text(
                  'Ancienne recommandation du ${_date(r['createdAt'])} · ${_kinds[r['kind']] ?? r['kind']} · ${_status[r['status']] ?? r['status']}',
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Bulle(
                    bot: true,
                    child: _Conseil(
                      facts: r['facts'],
                      hypothesis: r['hypothesis'],
                      action: r['action'],
                    ),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }
}

/// Un fil : bulles du bot à gauche, questions de l'éleveur à droite ; champ de question si le fil est ouvert.
class _Fil extends StatefulWidget {
  const _Fil({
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
  State<_Fil> createState() => _FilState();
}

class _FilState extends State<_Fil> {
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
      if (r['targetError'] != null) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Cible de la réponse refusée par le serveur : ${r['targetError']}',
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
    final notes = ((d['notes'] as List?) ?? const []).cast<String>();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Fil du ${_date(d['createdAt'])} · $asked / $max questions',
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
              final msgs = snap.data!.docs.map((m) => m.data()).toList();
              if (msgs.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text('Claude n\'a proposé aucun conseil.'),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final m in msgs)
                    _Message(
                      m,
                      leekId: (d['leekId'] as num?)?.toInt(),
                      farmerId: widget.readOnly ? null : widget.farmerId,
                    ),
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
                    child: ValueListenableBuilder(
                      valueListenable: _busy,
                      builder: (_, busy, _) => Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _question,
                              enabled: !busy,
                              minLines: 1,
                              maxLines: 5,
                              maxLength: _maxQuestion,
                              decoration: const InputDecoration(
                                labelText: 'Ta question',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: busy ? null : _send,
                            child: Text(busy ? 'Envoi…' : 'Envoyer'),
                          ),
                        ],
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
  const _Message(this.m, {this.leekId, this.farmerId});
  final Map<String, dynamic> m;
  final int? leekId;
  final int? farmerId;

  static const _types = {'capital': 'Capital', 'arme': 'Arme', 'puce': 'Puce'};

  @override
  Widget build(BuildContext context) {
    final bot = m['role'] == 'bot';
    final kind = m['kind'];
    final type = _types[m['type']];
    return Bulle(
      bot: bot,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Conseil dont la cible est refusée par le serveur : réduit à une ligne grise, le texte de Claude derrière
          // « Voir », pour ne pas lire « fais ceci » suivi d'un démenti.
          if (kind == 'recommandation' && m['targetError'] != null)
            _Ecarte(m)
          else if (kind == 'recommandation') ...[
            Text(
              '${type == null ? '' : '$type · '}${m['title'] ?? ''}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            _Conseil(
              facts: m['facts'],
              hypothesis: m['hypothesis'],
              action: m['action'],
            ),
          ] else
            SelectableText(m['text'] as String? ?? ''),
          if (m['target'] is Map && m['targetError'] == null)
            _Cible(
              Map<String, dynamic>.from(m['target']),
              leekId: leekId,
              farmerId: farmerId,
            ),
          if (m['targetError'] != null && kind != 'recommandation')
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Cible refusée par le serveur : ${m['targetError']}. Ne l\'applique pas telle quelle.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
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

/// Faits, hypothèse et action d'un conseil.
class _Conseil extends StatelessWidget {
  const _Conseil({this.facts, this.hypothesis, this.action});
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

/// Cible vérifiée par le serveur : gains de capital et coût, ou objet avec son état en direct (porté, dans
/// l'inventaire, à acheter) et l'objet remplacé. Fil actif (`farmerId` connu) : actions « Préparer cette
/// répartition », « Acheter », « Équiper ».
class _Cible extends StatelessWidget {
  const _Cible(this.t, {this.leekId, this.farmerId});
  final Map<String, dynamic> t;
  final int? leekId;
  final int? farmerId;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    final actif = farmerId != null && leekId != null;
    final Widget body;
    if (t['type'] == 'capital') {
      final gains = Map<String, dynamic>.from(t['gains'] as Map);
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final e in gains.entries)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StatIcon(e.key, size: 18),
                    const SizedBox(width: 4),
                    Text(
                      '+${e.value} ${statLabels[e.key] ?? e.key}',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: lw.stat(e.key, scheme),
                      ),
                    ),
                  ],
                ),
              Text(
                'coût ${t['cost']} / ${t['capital']} capital',
                style: TextStyle(color: lw.gold, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          if (actif)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: OutlinedButton.icon(
                icon: const Icon(HqIcons.preparerCapital),
                label: const Text('Préparer cette répartition'),
                // Rien n'est dépensé ici : la fiche s'ouvre avec les points en attente, à valider là-bas.
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => PoireauPage(
                      leekId: leekId!,
                      capitalPrepare: {
                        for (final e in gains.entries)
                          if (e.value is num) e.key: (e.value as num).toInt(),
                      },
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    } else {
      final kind = t['kind'] as String;
      final item = t['item'] as int;
      body = ValueListenableBuilder(
        valueListenable: catalog,
        builder: (context, cat, _) {
          final info = cat['${kind}_$item'] as Map?;
          Widget ligne(String? etat) => Row(
            children: [
              ItemImage(
                kind: kind,
                name: info?['name'] as String? ?? '${t['name']}',
                size: 32,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${t['name']} (niv. ${t['level']})'
                  '${etat == null ? '' : ' · $etat'}'
                  '${t['replacesName'] == null || etat == 'équipé' ? '' : ' · remplace ${t['replacesName']}'}',
                ),
              ),
            ],
          );
          if (leekId == null) return ligne(null);
          // État lu en direct (et non le statut figé à la vérification) ; actions sous la ligne : dans une Row,
          // le message de résultat (pleine largeur) écrasait le texte.
          return PoireauEtCompte(
            leekId: leekId!,
            builder: (context, leek, account) {
              final etat = leek == null || account == null
                  ? null
                  : etatObjet(
                      kind: kind,
                      item: item,
                      leek: leek,
                      account: account,
                    );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ligne(switch (etat) {
                    EtatObjet.porte => 'équipé',
                    EtatObjet.inventaire => 'dans l\'inventaire',
                    EtatObjet.absent => 'à acheter',
                    null => null,
                  }),
                  if (actif && etat != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, left: 40),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          EquiperBouton(
                            leekId: leekId!,
                            kind: kind,
                            itemId: item,
                            replaces: (t['replaces'] as num?)?.toInt(),
                          ),
                          if (etat != EtatObjet.porte)
                            AcheterBouton(
                              farmerId: farmerId!,
                              kind: kind,
                              itemId: item,
                            ),
                        ],
                      ),
                    ),
                ],
              );
            },
          );
        },
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Cible vérifiée par le serveur',
            style: TextStyle(color: lw.greenText, fontSize: 12),
          ),
          const SizedBox(height: 2),
          body,
        ],
      ),
    );
  }
}

/// Conseil écarté : sa cible a été refusée par le serveur (règle du jeu ou garde du remplacement).
class _Ecarte extends StatelessWidget {
  const _Ecarte(this.m);
  final Map<String, dynamic> m;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        leading: Icon(Icons.block, color: scheme.onSurfaceVariant),
        title: Text(
          'Conseil écarté : ${m['title'] ?? ''}',
          style: TextStyle(
            color: scheme.onSurfaceVariant,
            decoration: TextDecoration.lineThrough,
          ),
        ),
        subtitle: Text(
          'Le serveur l\'a refusé : ${m['targetError']}.',
          style: small?.copyWith(color: scheme.onSurfaceVariant),
        ),
        children: [
          Text(
            'Ce que Claude proposait (à ne pas appliquer) :',
            style: small?.copyWith(fontStyle: FontStyle.italic),
          ),
          const SizedBox(height: 4),
          _Conseil(
            facts: m['facts'],
            hypothesis: m['hypothesis'],
            action: m['action'],
          ),
        ],
      ),
    );
  }
}
