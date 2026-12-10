import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/etats.dart';
import '../../core/server.dart';
import '../reglages/menu_compte.dart';

/// Ticket terminé (`FINAL` de functions/src/tickets.ts) : appliqué, refusé, traité ou fermé.
bool ticketFini(Map<String, dynamic> t) =>
    const {'applique', 'refuse', 'traite', 'ferme'}.contains(t['status']);

/// Libellé et couleur de l'état d'un ticket (`aiRequests.status`, rangé par `syncTickets`).
(String, Color) etatTicket(BuildContext context, Map<String, dynamic> t) {
  final c = Theme.of(context).colorScheme;
  final auto = t['auto'] == true;
  return switch (t['status']) {
    'applique' => ('Appliqué et déployé', Colors.green.shade700),
    'echec' => ('Non appliqué', c.error),
    'en-cours' => ('Application automatique en cours', c.primary),
    'propose' => ('Proposition à valider', Colors.orange.shade800),
    'valide' => ('Validé, en attente du traitement', c.primary),
    'refuse' => ('Refusé', c.outline),
    'traite' => ('Traité', Colors.green.shade700),
    'ferme' => ('Fermé', c.outline),
    _ => (
      auto
          ? 'Application automatique en cours'
          : 'En attente d\'une proposition',
      c.outline,
    ),
  };
}

/// Ouvre un lien GitHub en https ; tout autre lien est refusé.
Future<void> ouvrirGithub(BuildContext context, String? url) async {
  final messenger = ScaffoldMessenger.of(context);
  final uri = url == null ? null : Uri.tryParse(url);
  final ok =
      uri != null &&
      uri.scheme == 'https' &&
      uri.host == 'github.com' &&
      await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!ok) {
    messenger.showSnackBar(
      const SnackBar(content: Text('Impossible d\'ouvrir le lien.')),
    );
  }
}

/// Page d'un ticket : son état, la réponse du workflow (tickets automatiques) ou la proposition de traitement de la
/// session du dépôt d'IA, avec « Valider le traitement » et « Refuser » (`decideTicket`).
class TicketPage extends StatefulWidget {
  const TicketPage({super.key, required this.id});
  final String id;

  @override
  State<TicketPage> createState() => _TicketPageState();
}

class _TicketPageState extends State<TicketPage> {
  bool _busy = false;
  int _essai = 0;

  Future<void> _decider(String action) async {
    String? reason;
    if (action == 'refuser') {
      final ctrl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Refuser la proposition'),
          content: TextField(
            controller: ctrl,
            maxLines: 3,
            maxLength: 1000,
            decoration: const InputDecoration(
              labelText: 'Raison (facultatif)',
              hintText: 'Elle sera écrite dans le ticket, qui sera fermé.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Refuser et fermer'),
            ),
          ],
        ),
      );
      reason = ctrl.text;
      ctrl.dispose();
      if (ok != true) return;
    } else {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Valider le traitement ?'),
          content: const Text(
            'L\'étiquette de validation sera posée sur le ticket : la session du dépôt d\'IA '
            'implémentera la proposition telle qu\'elle est écrite.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Valider le traitement'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await callServer('decideTicket', {
        'id': widget.id,
        'action': action,
        'reason': ?reason,
      });
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            action == 'valider'
                ? 'Traitement validé : la session du dépôt d\'IA peut l\'implémenter.'
                : 'Proposition refusée, ticket fermé.',
          ),
        ),
      );
    } on ServerException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Ticket'), actions: const [MenuCompte()]),
    body: StreamBuilder(
      key: ValueKey(_essai),
      stream: FirebaseFirestore.instance
          .doc('aiRequests/${widget.id}')
          .snapshots(),
      builder: (context, snap) {
        if (snap.hasError) {
          return EtatErreur(
            'Ticket illisible.',
            detail: snap.error,
            onRetry: () => setState(() => _essai++),
          );
        }
        if (!snap.hasData) return const EtatChargement();
        final t = snap.data!.data();
        if (t == null) return const EtatVide('Ticket introuvable.');
        final (etat, couleur) = etatTicket(context, t);
        final auto = t['auto'] == true;
        final bot = t['bot'] as Map<String, dynamic>?;
        final prop = t['proposal'] as Map<String, dynamic>?;
        final status = t['status'];
        final decidable = !auto && (status == 'propose' || status == 'attente');
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              '${t['title'] ?? ''}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text('n° ${t['issueNumber']} · ${t['repo'] ?? ''}'),
            const SizedBox(height: 12),
            Text(
              etat,
              style: TextStyle(color: couleur, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              auto
                  ? 'Ce changement est appliqué, testé et déployé sans relecture par le dépôt d\'IA.'
                  : 'La session du dépôt d\'IA propose un traitement en commentaire. '
                        'Elle ne l\'implémente qu\'après ta validation.',
            ),
            if (bot != null) ...[
              const SizedBox(height: 16),
              Text(
                'Réponse du dépôt d\'IA',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              SelectableText('${bot['body'] ?? ''}'),
            ],
            if (!auto) ...[
              const SizedBox(height: 16),
              Text(
                'Proposition de traitement',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              if (prop == null)
                const Text('Pas encore de proposition dans le ticket.')
              else ...[
                Text(
                  'Par ${prop['author']}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                SelectableText('${prop['body'] ?? ''}'),
              ],
            ],
            if (decidable) ...[
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _busy || prop == null
                        ? null
                        : () => _decider('valider'),
                    icon: const Icon(Icons.check),
                    label: const Text('Valider le traitement'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _decider('refuser'),
                    icon: const Icon(Icons.close),
                    label: const Text('Refuser'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 24),
            TextButton.icon(
              onPressed: () => ouvrirGithub(context, t['issueUrl'] as String?),
              icon: const Icon(Icons.open_in_new),
              label: const Text('Voir le ticket sur GitHub'),
            ),
          ],
        );
      },
    ),
  );
}
