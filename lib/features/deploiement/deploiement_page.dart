import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/icones.dart';
import '../../core/server.dart';
import '../equipe/ticket_page.dart';
import '../reglages/menu_compte.dart';
import 'deployer_hq.dart';
import 'en_ligne.dart';
import 'journal.dart';
import 'reglages_deploiement.dart';
import 'sonde_moteur.dart';
import 'textes.dart';
import 'versions_publiees.dart';

/// Déploiement des IA du dépôt d'IA de l'utilisateur, en cinq blocs : ce qui est en ligne sur chaque compte (toutes
/// origines, quel que soit le mode), ce qui attend dans le dépôt, les versions publiées (redéploiement d'une version
/// antérieure), les réglages (« Qui déploie » : `workflow` lance `deploy-leek.yml`, `hq` écrit par `startDeploy`,
/// ADR-003) et le journal des derniers déploiements ; pour l'administrateur, la sonde du moteur (ADR-005).
class DeploiementPage extends StatefulWidget {
  const DeploiementPage({super.key});

  @override
  State<DeploiementPage> createState() => _DeploiementPageState();
}

class _DeploiementPageState extends State<DeploiementPage>
    with SingleTickerProviderStateMixin {
  final _status = ValueNotifier<Map?>(null);
  final _error = ValueNotifier<String?>(null);
  final _busy = ValueNotifier<bool>(false);

  /// Déploiement par HQ lancé depuis cet écran, suivi sous « En ligne ».
  final _lance = ValueNotifier<String?>(null);

  /// Incrémenté pour relire les versions publiées (fin d'un déploiement, « Actualiser »).
  final _versionsTick = ValueNotifier<int>(0);

  /// Icône « Actualiser » qui tourne pendant la lecture.
  late final _rotation = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _rotation.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    _rotation.repeat();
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
    } finally {
      if (mounted) {
        _rotation
          ..stop()
          ..reset();
      }
    }
  }

  /// « Actualiser » : état du déploiement et, si le bloc est ouvert, versions publiées.
  Future<void> _actualiser() async {
    _versionsTick.value++;
    await _load();
  }

  void _onLance(String id) {
    _lance.value = id;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Déploiement lancé : suivi sous « En ligne ».'),
      ),
    );
  }

  /// Fin d'un déploiement par HQ : ce qui est en ligne et les versions publiées sont relus.
  void _finDeploiement() {
    if (!mounted) return;
    _versionsTick.value++;
    _load();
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
    final d = iso == null ? null : DateTime.tryParse(iso);
    return d == null ? '?' : jourHeure(d);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Déploiement des IA'),
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            icon: RotationTransition(
              turns: _rotation,
              child: const Icon(HqIcons.actualiser),
            ),
            onPressed: _actualiser,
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
            final theme = Theme.of(context);
            final hq = s['mode'] == 'hq';
            final comptes = [
              for (final c in (s['comptes'] as List? ?? const []))
                if (c is Map) c,
            ];
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (error != null)
                  Text(
                    'Dernière actualisation en échec : $error',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                BlocEnLigne(
                  comptes: comptes,
                  hq: hq,
                  publicationsErreur: s['publicationsErreur'] as String?,
                  onLance: _onLance,
                ),
                ValueListenableBuilder(
                  valueListenable: _lance,
                  builder: (_, id, _) => id == null
                      ? const SizedBox.shrink()
                      : SuiviDeploiement(
                          id,
                          key: ValueKey(id),
                          onFin: _finDeploiement,
                        ),
                ),
                const Divider(height: 32),
                _DansLeDepot(
                  s,
                  hq: hq,
                  busy: _busy,
                  onDeployWorkflow: () => _deploy(s),
                  onLance: _onLance,
                ),
                const _DemandesEnCours(),
                const Divider(height: 32),
                ValueListenableBuilder(
                  valueListenable: _versionsTick,
                  builder: (_, tick, _) => BlocVersions(
                    comptes: comptes,
                    hq: hq,
                    onLance: _onLance,
                    tick: tick,
                  ),
                ),
                ReglagesDeploiement(hq: hq, onChanged: _load),
                const SondeMoteur(),
                ValueListenableBuilder(
                  valueListenable: _lance,
                  builder: (_, id, _) => JournalDeploiements(
                    runs: s['runs'] as List? ?? const [],
                    hq: hq,
                    suivi: id,
                    onFin: _finDeploiement,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// « Dans le dépôt » : dépôt et branche, changements pas encore en ligne (par rapport au dernier déploiement du mode
/// courant : tag `leek-*` du workflow, ou dernier déploiement réussi par HQ), bouton de déploiement du mode et aperçu.
class _DansLeDepot extends StatelessWidget {
  const _DansLeDepot(
    this.s, {
    required this.hq,
    required this.busy,
    required this.onDeployWorkflow,
    required this.onLance,
  });
  final Map s;
  final bool hq;
  final ValueNotifier<bool> busy;
  final VoidCallback onDeployWorkflow;
  final ValueChanged<String> onLance;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = s['pending'] as List? ?? const [];
    final runs = s['runs'] as List? ?? const [];
    final running = runs.any((r) => r['status'] != 'completed');
    final reference = hq
        ? 'le dernier déploiement réussi par HQ'
        : 'le dernier tag leek-* du workflow';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Dans le dépôt', style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        SelectableText(
          '${s['repo']} · branche ${s['branch']} : ${libelleVersion(s['head']['number'], s['head']['sha'], s['head']['build'])} — ${s['head']['version'] ?? s['head']['subject']}',
        ),
        const SizedBox(height: 4),
        Text(
          s['deployed'] == null
              ? 'Aucune référence de déploiement ($reference) : déploie pour mettre les IA à jour.'
              : s['srcChanged'] != true
              ? 'Le code des IA n\'a pas changé depuis $reference.'
              : 'Le code des IA a changé depuis $reference.',
          style: theme.textTheme.bodyMedium,
        ),
        if (pending.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            'Changements pas encore en ligne (${pending.length})',
            style: theme.textTheme.titleMedium,
          ),
          for (final c in pending)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text('${c['version'] ?? c['subject']}'),
              subtitle: Text(
                '${c['sha']} · ${_DeploiementPageState._date(c['date'] as String?)}',
              ),
            ),
        ],
        const SizedBox(height: 12),
        if (hq)
          BoutonHq(s, onLance: onLance)
        else ...[
          ValueListenableBuilder(
            valueListenable: busy,
            builder: (_, b, _) => FilledButton.icon(
              onPressed: b || running ? null : onDeployWorkflow,
              icon: const Icon(Icons.rocket_launch),
              label: Text(
                running
                    ? 'Déploiement en cours…'
                    : 'Déployer sur tous les comptes',
              ),
            ),
          ),
          const SizedBox(height: 8),
          const ApercuDeploiement(),
        ],
      ],
    );
  }
}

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
