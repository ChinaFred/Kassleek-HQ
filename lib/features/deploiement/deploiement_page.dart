import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../equipe/ticket_page.dart';
import '../reglages/menu_compte.dart';

/// Redéploiement des IA du dépôt d'IA de l'utilisateur : état (déployé / en attente), lancement, suivi des runs.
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
            icon: const Icon(Icons.refresh),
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
                SelectableText(
                  'Déployé : ${deployed == null ? 'aucun tag' : '${_version(deployed['number'], deployed['sha']?.toString().substring(0, 7) ?? '?')} · ${deployed['tag']}'}',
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
                  upToDate ? 'Le code des IA sur leek est à jour.' : 'Le code des IA a changé depuis le dernier déploiement.',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 16),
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
                const SizedBox(height: 24),
                Text(
                  'Derniers déploiements',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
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
            'Demandes en cours (${docs.length})',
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
/// inchangé ou présent seulement sur le site. `previewDeploy` n'écrit ni sur Leek Wars ni dans le dépôt d'IA.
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
                  Pastille('${siteSeulement.length} seulement sur le site'),
                ],
              ),
              _Liste('Dossiers à créer', creerDossiers),
              _Liste('IA à créer', creer),
              _Liste('IA à mettre à jour', maj),
              _Liste(
                'Présentes seulement sur le site (gardées)',
                siteSeulement,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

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
