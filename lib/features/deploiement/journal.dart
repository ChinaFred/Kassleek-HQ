import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/icones.dart';
import '../../core/pastilles.dart';
import '../../core/theme.dart';
import 'textes.dart';

/// Derniers déploiements par HQ de l'utilisateur, du plus récent au plus ancien.
// Sans orderBy : la requête ne dépend d'aucun index composite (filtre ownerUid seul), le tri se fait ici.
Query<Map<String, dynamic>> deploiements() => mine('deployments');

/// Les [n] déploiements les plus récents d'un instantané.
List<QueryDocumentSnapshot<Map<String, dynamic>>> recents(
  QuerySnapshot<Map<String, dynamic>>? snap,
  int n,
) {
  num t(QueryDocumentSnapshot<Map<String, dynamic>> d) {
    final v = d.data()['createdAt'];
    return v is Timestamp ? v.millisecondsSinceEpoch : (v is num ? v : 0);
  }

  final docs = [...?snap?.docs]..sort((a, b) => t(b).compareTo(t(a)));
  return docs.take(n).toList();
}

String _quand(Object? t) {
  final d = (t as Timestamp?)?.toDate();
  return d == null ? '?' : jourHeure(d);
}

Color couleurEtat(BuildContext context, Object? etat) {
  final lw = LwColors.of(context);
  return switch (etat) {
    'ok' => lw.winText,
    'échec' => lw.lossText,
    'partiel' || 'en cours' || 'en attente' => lw.gold,
    _ => Theme.of(context).colorScheme.onSurfaceVariant,
  };
}

/// Ouvre une page GitHub (run du workflow) dans le navigateur.
Future<void> ouvrirGithub(BuildContext context, String url) async {
  final messenger = ScaffoldMessenger.of(context);
  final ok = await launchUrl(
    Uri.parse(url),
    mode: LaunchMode.externalApplication,
  );
  if (!ok) {
    messenger.showSnackBar(
      const SnackBar(content: Text('Impossible d\'ouvrir la page GitHub.')),
    );
  }
}

/// « Derniers déploiements » : ceux de HQ (Firestore, suivis en direct) et les runs du workflow (`deployStatus.runs`),
/// affichés quel que soit le mode. Le serveur ne lit les runs qu'en mode `workflow`.
class JournalDeploiements extends StatelessWidget {
  const JournalDeploiements({
    super.key,
    required this.runs,
    required this.hq,
    required this.suivi,
    this.onFin,
  });
  final List runs;
  final bool hq;

  /// Fin d'un déploiement suivi ici (lancé ailleurs : ticket, autre appareil).
  final VoidCallback? onFin;

  /// Déploiement déjà suivi plus haut (lancé depuis l'écran) : pas suivi une seconde fois ici.
  final String? suivi;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 24),
        Text('Derniers déploiements', style: theme.textTheme.titleMedium),
        _JournalHq(suivi: suivi, onFin: onFin),
        const SizedBox(height: 8),
        Text('Par le workflow GitHub', style: theme.textTheme.titleSmall),
        if (hq && runs.isEmpty)
          Text(
            'Non relus en mode HQ : le workflow deploy-leek.yml n\'est plus lancé.',
            style: theme.textTheme.bodySmall,
          )
        else if (runs.isEmpty)
          Text('Aucun run du workflow.', style: theme.textTheme.bodySmall),
        for (final r in runs) _Run(r as Map),
      ],
    );
  }
}

/// Run du workflow ; un appui ouvre sa page GitHub quand le serveur en donne l'URL.
class _Run extends StatelessWidget {
  const _Run(this.r);
  final Map r;

  static (IconData, String) _etat(Map r) =>
      switch ((r['status'], r['conclusion'])) {
        ('completed', 'success') => (Icons.check_circle, 'Réussi'),
        ('completed', 'failure') => (Icons.error, 'Échec'),
        ('completed', 'cancelled') => (Icons.cancel, 'Annulé'),
        ('completed', _) => (Icons.help, '${r['conclusion']}'),
        _ => (Icons.hourglass_top, 'En cours'),
      };

  @override
  Widget build(BuildContext context) {
    final (icon, label) = _etat(r);
    final url = r['url'];
    final date = DateTime.tryParse('${r['createdAt']}');
    final release = r['release'];
    final echec = r['conclusion'] == 'failure';
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        icon,
        color: echec ? Theme.of(context).colorScheme.error : null,
      ),
      title: Text(
        '$label · ${libelleVersion(r['number'], r['sha'], r['build'])}',
      ),
      subtitle: Text(
        [
          '${date == null ? '?' : jourHeure(date)} · ${r['event'] == 'workflow_dispatch' ? 'lancé à la main' : r['event']} · run ${r['id']}',
          if (release is String && release.isNotEmpty) release,
        ].join('\n'),
      ),
      isThreeLine: release is String && release.isNotEmpty,
      trailing: url is String
          ? const Tooltip(
              message: 'Voir le run sur GitHub',
              child: Icon(HqIcons.voirSurGithub),
            )
          : null,
      onTap: url is String ? () => ouvrirGithub(context, url) : null,
    );
  }
}

/// Journal des 10 derniers déploiements par HQ ; ceux en cours sont suivis en direct, compte par compte.
class _JournalHq extends StatefulWidget {
  const _JournalHq({required this.suivi, this.onFin});
  final String? suivi;
  final VoidCallback? onFin;

  @override
  State<_JournalHq> createState() => _JournalHqState();
}

class _JournalHqState extends State<_JournalHq> {
  int _essai = 0;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    key: ValueKey(_essai),
    stream: deploiements().snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur(
          'Journal des déploiements illisible.',
          detail: snap.error,
          onRetry: () => setState(() => _essai++),
        );
      }
      final docs = recents(snap.data, 10);
      final enCours = docs.where(
        (d) => d.data()['etat'] == 'en cours' && d.id != widget.suivi,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final d in enCours) SuiviDeploiement(d.id, onFin: widget.onFin),
          const SizedBox(height: 8),
          Text('Par HQ', style: Theme.of(context).textTheme.titleSmall),
          if (snap.hasData && docs.isEmpty)
            Text(
              'Aucun déploiement par HQ pour l\'instant.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          for (final d in docs)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(
                '${libelleVersion(d.data()['numero'], d.data()['srcSha7'], d.data()['build'])} — ${d.data()['titre'] ?? ''}',
              ),
              subtitle: Text(
                [
                  'commit ${d.data()['sha7']} · ${_quand(d.data()['createdAt'])}',
                  if (d.data()['retour'] == true)
                    'retour${d.data()['versionRemplacee'] is num ? ' depuis la version ${d.data()['versionRemplacee']}' : ''}',
                  if (d.data()['auteur'] case final String a) a,
                ].join(' · '),
              ),
              trailing: Pastille(
                '${d.data()['etat']}',
                color: couleurEtat(context, d.data()['etat']),
              ),
              children: [ComptesDeploiement(d.data())],
            ),
        ],
      );
    },
  );
}

/// Suivi en direct d'un déploiement (`deployments/{id}`) ; à la fin, « Version N en ligne sur k comptes. » et [onFin].
class SuiviDeploiement extends StatefulWidget {
  const SuiviDeploiement(this.id, {super.key, this.onFin});
  final String id;
  final VoidCallback? onFin;

  @override
  State<SuiviDeploiement> createState() => _SuiviDeploiementState();
}

class _SuiviDeploiementState extends State<SuiviDeploiement> {
  bool _finSignalee = false;
  int _essai = 0;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    key: ValueKey(_essai),
    stream: FirebaseFirestore.instance
        .doc('deployments/${widget.id}')
        .snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur(
          'Suivi du déploiement ${widget.id} illisible.',
          detail: snap.error,
          onRetry: () => setState(() => _essai++),
        );
      }
      final d = snap.data?.data();
      if (d == null) return const SizedBox.shrink();
      final fin = d['etat'] != 'en cours' ? messageFin(d) : null;
      if (fin != null && !_finSignalee) {
        _finSignalee = true;
        // Après le rendu : l'écran relit ce qui est en ligne.
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => widget.onFin?.call(),
        );
      }
      final theme = Theme.of(context);
      return Card(
        margin: const EdgeInsets.only(top: 16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                fin ??
                    '${d['etat'] == 'en cours' ? 'En cours' : 'Déploiement ${d['etat']}'} : '
                        '${libelleVersion(d['numero'], d['srcSha7'], d['build'])} — ${d['titre'] ?? ''}',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: fin == null ? null : couleurEtat(context, d['etat']),
                ),
              ),
              const SizedBox(height: 4),
              if (d['etat'] == 'en cours') const LinearProgressIndicator(),
              ComptesDeploiement(d),
            ],
          ),
        ),
      );
    },
  );
}

/// État de chaque compte d'un déploiement, dans l'ordre d'écriture.
class ComptesDeploiement extends StatelessWidget {
  const ComptesDeploiement(this.d, {super.key});
  final Map<String, dynamic> d;

  @override
  Widget build(BuildContext context) {
    final comptes = (d['comptes'] as Map?) ?? const {};
    final ordre = [
      for (final f in (d['ordre'] as List?) ?? const []) '$f',
      for (final k in comptes.keys)
        if (!((d['ordre'] as List?) ?? const []).map((f) => '$f').contains(k))
          '$k',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final k in ordre)
          if (comptes[k] case final Map c)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Row(
                children: [
                  Expanded(child: Text('${c['nom'] ?? k}')),
                  Pastille(
                    '${c['etat']}',
                    color: couleurEtat(context, c['etat']),
                  ),
                ],
              ),
              subtitle: Text(
                [
                  if (c['aEcrire'] != null)
                    '${c['faits'] ?? 0}/${c['aEcrire']} écriture(s)',
                  '${c['dossiers'] ?? 0} dossier(s) créé(s), ${c['creees'] ?? 0} IA créée(s), ${c['maj'] ?? 0} mise(s) à jour, ${c['inchangees'] ?? 0} inchangée(s)',
                  if (c['corbeille'] case final Map t) ...[
                    'Corbeille : ${t['supprimees'] ?? 0} IA et ${t['dossiersSupprimes'] ?? 0} dossier(s) supprimé(s), '
                        '${t['gardees'] ?? 0} IA gardée(s) (poireau ou import), ${t['dossiersGardes'] ?? 0} dossier(s) gardé(s), '
                        '${t['erreurs'] ?? 0} erreur(s)',
                    if (t['refus'] case final String refus) refus,
                    if ((t['nonConfirmees'] ?? 0) != 0)
                      '${t['nonConfirmees']} élément(s) absent(s) de ta confirmation, laissé(s) sur le site : '
                          '${(t['nonConfirmeesChemins'] as List? ?? const []).join(', ')}',
                    for (final e in (t['echecs'] as List? ?? const [])) '$e',
                  ],
                  if (c['fichierVersion'] != null)
                    'DEPLOYED.ts ${c['fichierVersion']}',
                  if (c['erreur'] case final String e) e,
                ].join('\n'),
                style:
                    c['erreur'] != null ||
                        (c['corbeille'] is Map &&
                            (((c['corbeille'] as Map)['erreurs'] ?? 0) != 0 ||
                                (c['corbeille'] as Map)['refus'] != null))
                    ? TextStyle(color: Theme.of(context).colorScheme.error)
                    : null,
              ),
            ),
      ],
    );
  }
}
