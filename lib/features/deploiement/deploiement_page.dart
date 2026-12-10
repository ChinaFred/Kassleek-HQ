import '../../core/icones.dart';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../equipe/ticket_page.dart';
import '../reglages/menu_compte.dart';

/// Redéploiement des IA du dépôt d'IA de l'utilisateur : état (déployé / en attente), lancement, suivi. Deux modes
/// (ADR-003) : `workflow` lance `deploy-leek.yml` et suit ses runs ; `hq` écrit les IA par HQ (`startDeploy`).
class DeploiementPage extends StatefulWidget {
  const DeploiementPage({super.key});

  @override
  State<DeploiementPage> createState() => _DeploiementPageState();
}

class _DeploiementPageState extends State<DeploiementPage> {
  final _status = ValueNotifier<Map?>(null);
  final _error = ValueNotifier<String?>(null);
  final _busy = ValueNotifier<bool>(false);
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      // État des tickets relu sur GitHub (au plus toutes les 30 s côté serveur) ; un échec n'empêche pas l'écran.
      try {
        await callServer('syncTickets');
      } catch (e) {
        debugPrint('Tickets non relus : $e');
      }
      final s = await callServer('deployStatus') as Map;
      _status.value = s;
      _error.value = null;
      // Rafraîchit toutes les 15 s tant qu'un déploiement tourne, toutes les 30 s tant qu'une demande est en cours.
      final running = (s['runs'] as List).any(
        (r) => r['status'] != 'completed',
      );
      var demandes = 0;
      try {
        demandes = (await mine(
          'aiRequests',
        ).get()).docs.where((d) => !ticketFini(d.data())).length;
      } catch (e) {
        debugPrint('Demandes non comptées : $e');
      }
      _timer?.cancel();
      if ((running || demandes > 0) && mounted) {
        _timer = Timer(Duration(seconds: running ? 15 : 30), _load);
      }
    } on ServerException catch (e) {
      _error.value = e.message;
    }
  }

  Future<void> _deploy(Map s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Déployer les IA ?'),
        content: Text(
          'Le code de ${s['repo']}, branche ${s['branch']} (${s['head']['sha']}), sera envoyé sur les comptes Leek Wars de ce dépôt. '
          'Le workflow lance d\'abord les tests ; aucune IA n\'est supprimée.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Déployer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _busy.value = true;
    try {
      await callServer('deployAIs');
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Déploiement lancé.')));
      }
      await Future<void>.delayed(
        const Duration(seconds: 5),
      ); // le temps que GitHub crée le run
      await _load();
    } on ServerException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Déploiement : $e')));
      }
    } finally {
      _busy.value = false;
    }
  }

  static String _date(String? iso) {
    final d = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
    if (d == null) return '?';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)} ${two(d.hour)}:${two(d.minute)}';
  }

  static (IconData, String) _run(Map r) =>
      switch ((r['status'], r['conclusion'])) {
        ('completed', 'success') => (Icons.check_circle, 'Réussi'),
        ('completed', 'failure') => (Icons.error, 'Échec'),
        ('completed', 'cancelled') => (Icons.cancel, 'Annulé'),
        ('completed', _) => (Icons.help, '${r['conclusion']}'),
        _ => (Icons.hourglass_top, 'En cours'),
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Déploiement des IA'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            icon: const Icon(HqIcons.actualiser),
            onPressed: _load,
          ),
          const MenuCompte(),
        ],
      ),
      body: ValueListenableBuilder(
        valueListenable: _error,
        builder: (context, error, _) => ValueListenableBuilder(
          valueListenable: _status,
          builder: (context, s, _) {
            if (error != null && s == null) {
              return EtatErreur(
                'État du déploiement indisponible.',
                detail: error,
                onRetry: _load,
              );
            }
            if (s == null) {
              return const EtatChargement(message: 'Lecture du dépôt d\'IA…');
            }
            final pending = s['pending'] as List;
            final runs = s['runs'] as List;
            final running = runs.any((r) => r['status'] != 'completed');
            final deployed = s['deployed'] as Map?;
            final upToDate = s['srcChanged'] != true;
            final hq = s['mode'] == 'hq';
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (error != null)
                  Text(
                    'Dernière actualisation en échec : $error',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                _ModeDeploiement(hq: hq, onChanged: _load),
                const SizedBox(height: 12),
                SelectableText(
                  'Déployé : ${deployed == null ? (hq ? 'aucun déploiement réussi par HQ' : 'aucun tag') : [_version(deployed['number'], deployed['sha']?.toString().substring(0, 7) ?? '?'), if (deployed['tag'] != null) deployed['tag']].join(' · ')}',
                ),
                if (deployed?['release'] case final String r when r.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 16, bottom: 4),
                    child: Text(
                      r,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(fontStyle: FontStyle.italic),
                    ),
                  ),
                Text(
                  '${s['repo']} · branche ${s['branch']} : ${_version(s['head']['number'], s['head']['sha'])} — ${s['head']['version'] ?? s['head']['subject']}',
                ),
                const SizedBox(height: 8),
                Text(
                  hq && deployed == null
                      ? 'Aucun déploiement connu : déploie pour mettre les IA à jour.'
                      : upToDate
                      ? 'Le code des IA sur Leek Wars est à jour.'
                      : 'Le code des IA a changé depuis le dernier déploiement.',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 16),
                if (hq) ...[
                  _BoutonHq(s),
                  const _JournalHq(),
                ] else ...[
                  ValueListenableBuilder(
                    valueListenable: _busy,
                    builder: (_, busy, _) => FilledButton.icon(
                      onPressed: busy || running ? null : () => _deploy(s),
                      icon: const Icon(Icons.rocket_launch),
                      label: Text(
                        running
                            ? 'Déploiement en cours…'
                            : 'Déployer sur tous les comptes',
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const _ApercuDeploiement(),
                ],
                const _DemandesEnCours(),
                if (pending.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  Text(
                    'En attente (${pending.length})',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  for (final c in pending)
                    ListTile(
                      dense: true,
                      title: Text('${c['version'] ?? c['subject']}'),
                      subtitle: Text(
                        '${c['sha']} · ${_date(c['date'] as String?)}',
                      ),
                    ),
                ],
                if (!hq) ...[
                  const SizedBox(height: 24),
                  Text(
                    'Derniers déploiements',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ],
                for (final r in runs)
                  Builder(
                    builder: (_) {
                      final (icon, label) = _run(r as Map);
                      return ListTile(
                        dense: true,
                        leading: Icon(icon),
                        title: Text(
                          '$label · ${_version(r['number'], r['sha'])}',
                        ),
                        subtitle: Text(
                          [
                            '${_date(r['createdAt'] as String?)} · ${r['event'] == 'workflow_dispatch' ? 'lancé à la main' : r['event']}',
                            if (r['release'] case final String t
                                when t.isNotEmpty)
                              t,
                          ].join('\n'),
                        ),
                        isThreeLine:
                            r['release'] is String &&
                            (r['release'] as String).isNotEmpty,
                        trailing: SelectableText(
                          '${r['id']}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      );
                    },
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// « version N (commit) » quand la publication est numérotée, sinon le commit court.
String _version(Object? number, Object? sha) =>
    number is num ? 'version $number ($sha)' : '$sha';

/// Demandes de changement (profil, répliques, revue) envoyées depuis HQ et pas encore terminées : visibles dès
/// l'envoi, avant que le dépôt d'IA ne les applique et ne les déploie. Un appui ouvre le ticket.
class _DemandesEnCours extends StatelessWidget {
  const _DemandesEnCours();

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: mine('aiRequests').snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        debugPrint('Demandes illisibles : ${snap.error}');
        return const SizedBox.shrink();
      }
      final docs =
          (snap.data?.docs ?? const [])
              .where((d) => !ticketFini(d.data()))
              .toList()
            ..sort((a, b) {
              final ta = a.data()['createdAt'], tb = b.data()['createdAt'];
              return tb is Comparable && ta != null ? tb.compareTo(ta) : 0;
            });
      if (docs.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 24),
          Text(
            'Tickets en cours (${docs.length})',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final d in docs)
            Builder(
              builder: (context) {
                final t = d.data();
                final (etat, couleur) = etatTicket(context, t);
                return ListTile(
                  dense: true,
                  leading: Icon(Icons.hourglass_top, color: couleur),
                  title: Text('${t['title'] ?? 'Demande'}'),
                  subtitle: Text(
                    [
                      if (t['issueNumber'] != null)
                        'ticket n° ${t['issueNumber']}',
                      etat,
                    ].join(' · '),
                    style: TextStyle(color: couleur),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => TicketPage(id: d.id),
                    ),
                  ),
                );
              },
            ),
        ],
      );
    },
  );
}

/// Aperçu à blanc du déploiement par HQ (ADR-003, étape 1) : pour chaque compte, ce qui serait créé, mis à jour,
/// inchangé, mis à la corbeille (si demandé) ou gardé. `previewDeploy` n'écrit ni sur Leek Wars ni dans le dépôt d'IA.
class _ApercuDeploiement extends StatefulWidget {
  const _ApercuDeploiement();

  @override
  State<_ApercuDeploiement> createState() => _ApercuDeploiementState();
}

class _ApercuDeploiementState extends State<_ApercuDeploiement> {
  final _result = ValueNotifier<Map?>(null);
  final _error = ValueNotifier<String?>(null);
  final _busy = ValueNotifier<bool>(false);

  Future<void> _preview() async {
    _busy.value = true;
    _error.value = null;
    try {
      // La Function lit chaque IA de chaque compte, au débit de Leek Wars : jusqu'à 5 minutes.
      _result.value = await callServer(
        'previewDeploy',
        null,
        const Duration(seconds: 310),
      ) as Map;
    } on ServerException catch (e) {
      _error.value = e.message;
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _busy,
    builder: (context, busy, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          onPressed: busy ? null : _preview,
          icon: const Icon(Icons.preview),
          label: const Text('Aperçu du déploiement (sans écriture)'),
        ),
        if (busy)
          const EtatChargement(
            message: 'Lecture du dépôt et des IA de chaque compte… (jusqu\'à 5 minutes)',
          )
        else
          ValueListenableBuilder(
            valueListenable: _error,
            builder: (context, error, _) => error != null
                ? EtatErreur(
                    'Aperçu du déploiement indisponible.',
                    detail: error,
                    onRetry: _preview,
                  )
                : ValueListenableBuilder(
                    valueListenable: _result,
                    builder: (context, r, _) =>
                        r == null ? const SizedBox.shrink() : _Apercu(r),
                  ),
          ),
      ],
    ),
  );
}

class _Apercu extends StatelessWidget {
  const _Apercu(this.r);
  final Map r;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final checks = r['checks'] as Map;
    final (label, color) = _checks(context, '${checks['etat']}');
    final refus = r['refus'] as String?;
    final comptes = r['comptes'] as List;
    final noms = [
      for (final k in ['echecs', 'enCours'])
        if ((checks[k] as List).isNotEmpty)
          '${k == 'echecs' ? 'en échec' : 'en cours'} : ${(checks[k] as List).join(', ')}',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Aperçu de ${r['sha7']} — ${r['titre'] ?? r['sujet']}',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Pastille(label, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  [
                    '${checks['total']} check(s)',
                    if (checks['de'] case final String de)
                      'repris de $de (les commits suivants ne changent que des données)',
                    ...noms,
                    if (checks['message'] case final String m) m,
                  ].join(' · '),
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
          if (refus != null || r['deployable'] != true)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber, color: scheme.error, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      refus ?? 'Checks GitHub pas au vert : HQ refuserait ce commit.',
                      style: TextStyle(color: scheme.error),
                    ),
                  ),
                ],
              ),
            ),
          if (refus == null && comptes.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Aucun compte Leek Wars : ajoute-en un dans Équipe.'),
            ),
          for (final c in comptes) _Compte(c as Map),
        ],
      ),
    );
  }

  static (String, Color) _checks(BuildContext context, String etat) {
    final lw = LwColors.of(context);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return switch (etat) {
      'vert' => ('checks au vert', lw.winText),
      'rouge' => ('checks en échec', lw.lossText),
      'en_cours' => ('checks en cours', lw.gold),
      'aucun' => ('aucun check', muted),
      _ => ('checks illisibles', muted),
    };
  }
}

class _Compte extends StatelessWidget {
  const _Compte(this.c);
  final Map c;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final erreur = c['erreur'] as String?;
    List<String> liste(String k) =>
        (c[k] as List? ?? const []).map((e) => '$e').toList();
    final creerDossiers = liste('creerDossiers');
    final creer = liste('creer');
    final maj = liste('maj');
    final siteSeulement = [
      ...liste('siteSeulement'),
      for (final d in liste('dossiersSiteSeulement')) '$d/',
    ];
    final corbeille = c['corbeille'] as Map?;
    final erreurCorbeille = corbeille == null
        ? 'Corbeille non calculée par le serveur.'
        : corbeille['erreur'] as String?;
    final refusCorbeille = corbeille?['refus'] as String?;
    final aCorbeille = _cheminsCorbeille(corbeille);
    final gardees = [
      for (final g in (corbeille?['gardees'] as List? ?? const []))
        '${g['path']} — ${(g['poireaux'] as List? ?? const []).isNotEmpty ? 'utilisée par ${(g['poireaux'] as List).join(', ')}' : 'importée par ${(g['importeePar'] as List? ?? const []).join(', ')}'}',
      for (final d in (corbeille?['dossiersGardes'] as List? ?? const []))
        '$d/ — contient encore une IA gardée',
    ];
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${c['nom']}', style: theme.textTheme.titleSmall),
            if (erreur != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SelectableText(
                  erreur,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              )
            else ...[
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  Pastille('${creerDossiers.length} dossier(s) à créer'),
                  Pastille('${creer.length} IA à créer'),
                  Pastille('${maj.length} à mettre à jour'),
                  Pastille('${c['inchangees']} inchangée(s)'),
                  if (erreurCorbeille == null) ...[
                    Pastille('${aCorbeille.length} à la corbeille si demandé'),
                    Pastille('${gardees.length} gardée(s)'),
                  ] else
                    Pastille('${siteSeulement.length} seulement sur le site'),
                ],
              ),
              _Liste('Dossiers à créer', creerDossiers),
              _Liste('IA à créer', creer),
              _Liste('IA à mettre à jour', maj),
              if (erreurCorbeille != null) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SelectableText(
                    erreurCorbeille,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
                _Liste(
                  'Présentes seulement sur le site (gardées)',
                  siteSeulement,
                ),
              ] else ...[
                if (refusCorbeille != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: SelectableText(
                      refusCorbeille,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                _Liste('À mettre à la corbeille (si demandé)', aCorbeille),
                _Liste('Gardées (jouées par un poireau ou importées)', gardees),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// IA puis dossiers (suffixe `/`) qu'un compte mettrait à la corbeille, dans l'ordre du serveur.
List<String> _cheminsCorbeille(Map? corbeille) => [
  for (final p in (corbeille?['ia'] as List? ?? const [])) '$p',
  for (final d in (corbeille?['dossiers'] as List? ?? const [])) '$d/',
];

/// Liste repliable de chemins ; rien si elle est vide.
class _Liste extends StatelessWidget {
  const _Liste(this.titre, this.chemins);
  final String titre;
  final List<String> chemins;

  @override
  Widget build(BuildContext context) {
    if (chemins.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: Text(
        '$titre (${chemins.length})',
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      children: [SelectableText(chemins.join('\n'))],
    );
  }
}

/// Choix du chemin de déploiement (ADR-003) : un seul actif. Changement par `setDeployMode`, jamais écrit par l'app.
class _ModeDeploiement extends StatefulWidget {
  const _ModeDeploiement({required this.hq, required this.onChanged});
  final bool hq;
  final Future<void> Function() onChanged;

  @override
  State<_ModeDeploiement> createState() => _ModeDeploiementState();
}

class _ModeDeploiementState extends State<_ModeDeploiement> {
  final _busy = ValueNotifier<bool>(false);

  Future<void> _set(bool hq) async {
    _busy.value = true;
    try {
      await callServer('setDeployMode', {'mode': hq ? 'hq' : 'workflow'});
      await widget.onChanged();
    } on ServerException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Mode de déploiement : $e')));
      }
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _busy,
    builder: (context, busy, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Workflow GitHub')),
            ButtonSegment(value: true, label: Text('HQ')),
          ],
          selected: {widget.hq},
          onSelectionChanged: busy ? null : (v) => _set(v.first),
        ),
        const SizedBox(height: 4),
        Text(
          widget.hq
              ? 'HQ écrit lui-même les IA sur tes comptes, avec leurs mots de passe enregistrés ici. '
                    'Le jeton GitHub n\'a besoin que de la lecture. Le workflow deploy-leek.yml n\'est plus lancé.'
              : 'HQ lance le workflow deploy-leek.yml de ton dépôt, qui déploie avec les secrets Leek Wars de GitHub.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ),
  );
}

/// Derniers déploiements par HQ de l'utilisateur, du plus récent au plus ancien.
// Sans orderBy : la requête ne dépend d'aucun index composite (filtre ownerUid seul), le tri se fait ici.
Query<Map<String, dynamic>> _deploiements() => mine('deployments');

/// Les [n] déploiements les plus récents d'un instantané.
List<QueryDocumentSnapshot<Map<String, dynamic>>> _recents(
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

/// « Déployer avec HQ » : aperçu du commit de tête, confirmation, puis `startDeploy`. Grisé pendant un déploiement.
class _BoutonHq extends StatelessWidget {
  const _BoutonHq(this.s);
  final Map s;

  Future<void> _go(BuildContext context) async {
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _DeployerAvecHq(commit: '${s['head']['commit']}'),
      ),
    );
    if (id != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Déploiement lancé : suivi ci-dessous.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: _deploiements().snapshots(),
    builder: (context, snap) {
      if (snap.hasError) debugPrint('Déploiements illisibles : ${snap.error}');
      final running =
          _recents(snap.data, 1).firstOrNull?.data()['etat'] == 'en cours';
      // Journal illisible : le bouton reste actif, le serveur refuse de toute façon un second déploiement.
      final pret = snap.hasData || snap.hasError;
      return FilledButton.icon(
        onPressed: running || !pret ? null : () => _go(context),
        icon: const Icon(Icons.rocket_launch),
        label: Text(running ? 'Déploiement en cours…' : 'Déployer avec HQ'),
      );
    },
  );
}

/// Aperçu à blanc du commit, puis confirmation et lancement. Rend l'id du déploiement lancé.
class _DeployerAvecHq extends StatefulWidget {
  const _DeployerAvecHq({required this.commit});
  final String commit;

  @override
  State<_DeployerAvecHq> createState() => _DeployerAvecHqState();
}

class _DeployerAvecHqState extends State<_DeployerAvecHq> {
  final _result = ValueNotifier<Map?>(null);
  final _error = ValueNotifier<String?>(null);
  final _busy = ValueNotifier<bool>(false);

  /// Case « Mettre à la corbeille… », décochée par défaut.
  final _supprimer = ValueNotifier<bool>(false);

  /// IA et dossiers que la corbeille mettrait, tous comptes confondus (comptes refusés par le plafond exclus).
  static ({int ia, int dossiers}) _aCorbeille(Map r) {
    var ia = 0;
    var dossiers = 0;
    for (final c in r['comptes'] as List) {
      final t = (c as Map)['corbeille'];
      if (t is! Map || t['erreur'] != null || t['refus'] != null) continue;
      ia += (t['ia'] as List? ?? const []).length;
      dossiers += (t['dossiers'] as List? ?? const []).length;
    }
    return (ia: ia, dossiers: dossiers);
  }

  /// Chemins confirmés, par compte (`farmerId`) : ceux que la seconde confirmation affiche. Le serveur ne supprime
  /// que ceux-là, et seulement s'il les retrouve en refaisant la liste.
  static Map<String, List<String>> _confirmes(Map r) => {
    for (final c in r['comptes'] as List)
      if ((c as Map)['corbeille'] case final Map t)
        if (t['erreur'] == null && t['refus'] == null)
          '${c['farmerId']}': [
            for (final p in (t['ia'] as List? ?? const [])) '$p',
            for (final d in (t['dossiers'] as List? ?? const [])) '$d',
          ],
  };

  /// Seconde confirmation : chemins mis à la corbeille, compte par compte.
  Future<bool> _confirmerCorbeille(Map r) async {
    final theme = Theme.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mettre à la corbeille ?'),
        content: SizedBox(
          width: 520,
          child: ListView(
            shrinkWrap: true,
            children: [
              const Text(
                'Après les écritures, ces IA et dossiers absents du dépôt partent à la corbeille de Leek Wars. '
                'Les IA jouées par un poireau, les IA qu\'elles incluent ou importent, _oldLeekScript et les dossiers non vides sont gardés. '
                'HQ refait la liste au moment d\'écrire et ne supprime que les chemins affichés ici.',
              ),
              for (final c in r['comptes'] as List)
                if ((c as Map)['corbeille'] case final Map t) ...[
                  const SizedBox(height: 12),
                  Text('${c['nom']}', style: theme.textTheme.titleSmall),
                  if (t['erreur'] ?? t['refus'] case final String e)
                    Text(
                      '$e Rien n\'y est supprimé.',
                      style: TextStyle(color: theme.colorScheme.error),
                    )
                  else if (_cheminsCorbeille(t).isEmpty)
                    const Text('Rien à mettre à la corbeille.')
                  else
                    SelectableText(_cheminsCorbeille(t).join('\n')),
                ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.error,
              foregroundColor: theme.colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Déployer et mettre à la corbeille'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  @override
  void initState() {
    super.initState();
    _preview();
  }

  Future<void> _preview() async {
    _error.value = null;
    _result.value = null;
    try {
      _result.value = await callServer('previewDeploy', {
        'commit': widget.commit,
      }, const Duration(seconds: 310)) as Map;
    } on ServerException catch (e) {
      _error.value = e.message;
    }
  }

  Future<void> _deploy(Map r) async {
    final comptes = (r['comptes'] as List).length;
    final supprimer =
        _supprimer.value && _aCorbeille(r).ia + _aCorbeille(r).dossiers > 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Déployer avec HQ ?'),
        content: Text(
          'Le commit ${r['sha7']} — ${r['titre'] ?? r['sujet']} sera écrit sur $comptes compte(s), un compte à la fois. '
          '${supprimer ? 'Les IA absentes du dépôt sont ensuite mises à la corbeille (liste à confirmer à l\'étape suivante).' : 'Aucune IA n\'est supprimée.'} '
          'Pendant l\'écriture d\'un compte, HQ n\'y lance aucun combat ; '
          'un combat lancé ailleurs (site, autre outil) peut jouer un code mélangé.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Déployer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (supprimer && !await _confirmerCorbeille(r)) return;
    _busy.value = true;
    try {
      // Le serveur relit le commit et son code pour numéroter la version : jusqu'à 5 minutes.
      final res = await callServer('startDeploy', {
        'commit': r['commit'],
        'supprimer': supprimer,
        if (supprimer) 'corbeille': _confirmes(r),
      }, const Duration(seconds: 310)) as Map;
      if (mounted) Navigator.of(context).pop('${res['id']}');
    } on ServerException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Déploiement refusé : $e')));
      }
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Déployer avec HQ')),
    body: ValueListenableBuilder(
      valueListenable: _error,
      builder: (context, error, _) => error != null
          ? EtatErreur(
              'Aperçu du déploiement indisponible.',
              detail: error,
              onRetry: _preview,
            )
          : ValueListenableBuilder(
              valueListenable: _result,
              builder: (context, r, _) {
                if (r == null) {
                  return const EtatChargement(
                    message: 'Aperçu : lecture du dépôt et des IA de chaque compte… (jusqu\'à 5 minutes)',
                  );
                }
                final deployable =
                    r['refus'] == null &&
                    r['deployable'] == true &&
                    (r['comptes'] as List).isNotEmpty;
                final corbeille = _aCorbeille(r);
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _Apercu(r),
                    const SizedBox(height: 16),
                    if (corbeille.ia + corbeille.dossiers > 0)
                      ValueListenableBuilder(
                        valueListenable: _supprimer,
                        builder: (_, supprimer, _) => CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: supprimer,
                          onChanged: (v) => _supprimer.value = v ?? false,
                          title: Text(
                            'Mettre à la corbeille les ${corbeille.ia} IA absentes du dépôt',
                          ),
                          subtitle: Text(
                            '${corbeille.dossiers} dossier(s) vidé(s) aussi, sur tous tes comptes. '
                            'Les IA jouées par un poireau, ce qu\'elles importent et _oldLeekScript sont gardés. Une seconde confirmation liste les chemins.',
                          ),
                        ),
                      ),
                    ValueListenableBuilder(
                      valueListenable: _busy,
                      builder: (_, busy, _) => FilledButton.icon(
                        onPressed: busy || !deployable
                            ? null
                            : () => _deploy(r),
                        icon: const Icon(Icons.rocket_launch),
                        label: Text(busy ? 'Lancement…' : 'Déployer ce commit'),
                      ),
                    ),
                  ],
                );
              },
            ),
    ),
  );
}

String _quand(Object? t) {
  final d = (t as Timestamp?)?.toDate().toLocal();
  if (d == null) return '?';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)} ${two(d.hour)}:${two(d.minute)}';
}

Color _couleurEtat(BuildContext context, Object? etat) {
  final lw = LwColors.of(context);
  return switch (etat) {
    'ok' => lw.winText,
    'échec' => lw.lossText,
    'partiel' || 'en cours' => lw.gold,
    _ => Theme.of(context).colorScheme.onSurfaceVariant,
  };
}

/// Journal des 10 derniers déploiements par HQ ; celui en cours est suivi en direct, compte par compte.
class _JournalHq extends StatelessWidget {
  const _JournalHq();

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: _deploiements().snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        debugPrint('Journal des déploiements illisible : ${snap.error}');
        return const EtatErreur('Journal des déploiements illisible.');
      }
      final docs = _recents(snap.data, 10);
      final enCours = docs.where((d) => d.data()['etat'] == 'en cours');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final d in enCours) _Suivi(d.id),
          const SizedBox(height: 24),
          Text(
            'Derniers déploiements par HQ',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (snap.hasData && docs.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Aucun déploiement par HQ pour l\'instant.'),
            ),
          for (final d in docs)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(
                '${_version(d.data()['numero'], d.data()['srcSha7'])} — ${d.data()['titre'] ?? ''}',
              ),
              subtitle: Text(
                'commit ${d.data()['sha7']} · ${_quand(d.data()['createdAt'])}',
              ),
              trailing: Pastille(
                '${d.data()['etat']}',
                color: _couleurEtat(context, d.data()['etat']),
              ),
              children: [_Comptes(d.data())],
            ),
        ],
      );
    },
  );
}

/// Suivi en direct d'un déploiement (`deployments/{id}`).
class _Suivi extends StatelessWidget {
  const _Suivi(this.id);
  final String id;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: FirebaseFirestore.instance.doc('deployments/$id').snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        debugPrint('Déploiement $id illisible : ${snap.error}');
        return const EtatErreur('Suivi du déploiement illisible.');
      }
      final d = snap.data?.data();
      if (d == null) return const SizedBox.shrink();
      return Card(
        margin: const EdgeInsets.only(top: 16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'En cours : ${_version(d['numero'], d['srcSha7'])} — ${d['titre'] ?? ''}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              const LinearProgressIndicator(),
              _Comptes(d),
            ],
          ),
        ),
      );
    },
  );
}

/// État de chaque compte d'un déploiement, dans l'ordre d'écriture.
class _Comptes extends StatelessWidget {
  const _Comptes(this.d);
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
                    color: _couleurEtat(context, c['etat']),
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
