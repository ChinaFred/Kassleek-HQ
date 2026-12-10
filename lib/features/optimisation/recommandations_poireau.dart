import '../../core/icones.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/appel_claude.dart';
import '../../core/bulle.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../combats/releve.dart';
import '../reglages/cle_claude_dialog.dart';
import '../reglages/menu_compte.dart';
import 'fil_conseils.dart';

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
        // Délai du serveur (`adviseLeek`, 540 s) : l'app attend la réponse payée jusqu'au bout.
      }, const Duration(minutes: 9));
      final rejected = (r['rejected'] as List?)?.length ?? 0;
      if (rejected > 0) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '$rejected conseil(s) écarté(s) par HQ : la raison est sous chaque conseil.',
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
    // Appel lancé avant l'arrivée sur l'écran (marqueur du serveur) : bouton désactivé, le fil s'affiche à l'arrivée.
    final bouton = Align(
      alignment: Alignment.centerLeft,
      child: SuiviAppelClaude(
        cle: 'advise-$_leekId',
        builder: (_, appel) => ListenableBuilder(
          listenable: Listenable.merge([_busy, _releve]),
          builder: (_, _) {
            final occupe = _busy.value || appel != null;
            return FilledButton.tonalIcon(
              onPressed: occupe ? null : _ask,
              icon: occupe
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(HqIcons.claude),
              label: Text(
                !occupe
                    ? 'Demander des recommandations à Claude'
                    : !_busy.value
                    ? 'Claude travaille encore…'
                    : _releve.enCours
                    ? 'Relevé des combats…'
                    : 'Claude réfléchit…',
              ),
            );
          },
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
              FilConseils(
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
class _EquipementActuel extends StatefulWidget {
  const _EquipementActuel({required this.leekId});
  final int leekId;

  @override
  State<_EquipementActuel> createState() => _EquipementActuelState();
}

class _EquipementActuelState extends State<_EquipementActuel> {
  int _essai = 0;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    key: ValueKey(_essai),
    stream: FirebaseFirestore.instance
        .doc('leeks/${widget.leekId}')
        .snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur(
          'Lecture de l\'équipement impossible.',
          detail: snap.error,
          onRetry: () => setState(() => _essai++),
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
      final d = fils.first.data()['createdAt'];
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
            '${d is Timestamp ? 'Fil du ${dateDe(d)}' : 'Dernier fil'} · ${titres.join(' · ')}',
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

/// Fils précédents (lecture seule) et recommandations d'avant J9, par date, la plus récente d'abord.
class _Historique extends StatefulWidget {
  const _Historique({required this.leekId, required this.fils});
  final int leekId;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> fils;

  @override
  State<_Historique> createState() => _HistoriqueState();
}

class _HistoriqueState extends State<_Historique> {
  int _essai = 0;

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

  @override
  Widget build(BuildContext context) {
    final fils = widget.fils;
    return StreamBuilder(
      key: ValueKey(_essai),
      stream: mine('recommendations')
          .where('leekId', isEqualTo: widget.leekId)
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
                onRetry: () => setState(() => _essai++),
              ),
            for (final f in fils)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('Fil du ${dateDe(f.data()['createdAt'])}'),
                subtitle: Text('${f.data()['questions'] ?? 0} question(s)'),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilConseils(id: f.id, data: f.data(), readOnly: true),
                ],
              ),
            for (final r in anciennes)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(r['title'] as String? ?? ''),
                subtitle: Text(
                  'Ancienne recommandation du ${dateDe(r['createdAt'])} · ${_kinds[r['kind']] ?? r['kind']} · ${_status[r['status']] ?? r['status']}',
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Bulle(
                    bot: true,
                    child: ConseilTexte(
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
