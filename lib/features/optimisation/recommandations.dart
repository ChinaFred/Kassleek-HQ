import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/server.dart';

/// Recommandations Claude pour un poireau (équipement, profil ; config et speechs pour l'administrateur).
/// Rien n'est appliqué sans décision : config et speechs deviennent un ticket dans Leekwars-AIs après « Créer le ticket ».
class Recommandations extends StatefulWidget {
  const Recommandations({
    super.key,
    required this.leekName,
    required this.tables,
  });

  final String leekName;
  final Map<String, Object?> Function() tables;

  @override
  State<Recommandations> createState() => _RecommandationsState();
}

class _RecommandationsState extends State<Recommandations> {
  final _busy = ValueNotifier(false);
  late final Future<bool> _admin = FirebaseAuth.instance.currentUser!
      .getIdTokenResult()
      .then((t) => t.claims?['admin'] == true);

  static const _kinds = {
    'equipement': 'Équipement',
    'profil': 'Profil',
    'config': 'Configuration IA',
    'speech': 'Speechs',
  };
  static const _status = {
    'proposee': 'à décider',
    'issue-en-cours': 'ticket en cours, à vérifier sur GitHub',
    'issue': 'ticket créé',
    'appliquee': 'appliquée',
    'rejetee': 'rejetée',
  };

  void _snack(String m) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    }
  }

  Future<bool> _confirm(String title, String body, String ok) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(ok),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _ask() async {
    if (!await _confirm(
      'Recommandations pour ${widget.leekName} ?',
      'Envoie les statistiques, l\'équipement et l\'inventaire de ce poireau à Claude '
          '(et le code de son IA si tu es administrateur). Un appel facturé sur ta clé Claude, plafonné à 20 par jour.',
      'Demander',
    )) {
      return;
    }
    _busy.value = true;
    try {
      await callServer('recommend', {
        'leekName': widget.leekName,
        'tables': widget.tables(),
      }, const Duration(minutes: 5));
    } on ServerException catch (e) {
      _snack(e.message);
    } finally {
      _busy.value = false;
    }
  }

  Future<void> _decide(String id, String decision, String title) async {
    if (decision == 'issue' &&
        !await _confirm(
          'Créer le ticket ?',
          '« $title » devient une issue dans ChinaFred/Leekwars-AIs, à implémenter là-bas.',
          'Créer le ticket',
        )) {
      return;
    }
    try {
      final r = await callServer('decideRecommendation', {
        'id': id,
        'decision': decision,
      });
      if (decision == 'issue') _snack('Ticket créé : ${r['url']}');
    } on ServerException catch (e) {
      _snack(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: FutureBuilder(
          future: _admin,
          builder: (context, adminSnap) => StreamBuilder(
            stream: mine('recommendations')
                .where('leekName', isEqualTo: widget.leekName)
                .snapshots(),
            builder: (context, snap) {
              final recs = [...?snap.data?.docs]
                ..sort(
                  (a, b) => (b.data()['createdAt']?.millisecondsSinceEpoch ?? 0)
                      .compareTo(
                        a.data()['createdAt']?.millisecondsSinceEpoch ?? 0,
                      ),
                );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Recommandations pour ${widget.leekName}',
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      ValueListenableBuilder(
                        valueListenable: _busy,
                        builder: (_, busy, _) => FilledButton.tonalIcon(
                          onPressed: busy ? null : _ask,
                          icon: busy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.tips_and_updates_outlined),
                          label: Text(busy ? 'Analyse…' : 'Recommander'),
                        ),
                      ),
                    ],
                  ),
                  if (snap.hasError) Text('Erreur : ${snap.error}'),
                  if (snap.hasData && recs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('Aucune recommandation pour ce poireau.'),
                    ),
                  for (final d in recs.take(12))
                    _tile(d.id, d.data(), adminSnap.data == true, theme),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _tile(String id, Map<String, dynamic> r, bool admin, ThemeData theme) {
    final open = r['status'] == 'proposee';
    final ticket = r['kind'] == 'config' || r['kind'] == 'speech';
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      initiallyExpanded: open,
      title: Text(r['title'] ?? ''),
      subtitle: Text(
        '${_kinds[r['kind']] ?? r['kind']} · ${_status[r['status']] ?? r['status']}',
      ),
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (label, key) in [
          ('Faits', 'facts'),
          ('Hypothèse', 'hypothesis'),
          ('Action', 'action'),
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: SelectableText.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$label. ',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  TextSpan(text: '${r[key] ?? ''}'),
                ],
              ),
            ),
          ),
        if (ticket && (r['issueBody'] ?? '').isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Texte du ticket'),
            children: [
              SelectableText(r['issueBody'], style: theme.textTheme.bodySmall),
            ],
          ),
        if (r['issueUrl'] != null)
          SelectableText('Ticket #${r['issueNumber']} : ${r['issueUrl']}'),
        if (open)
          Wrap(
            spacing: 8,
            children: [
              if (ticket && admin)
                FilledButton(
                  onPressed: () => _decide(id, 'issue', r['title'] ?? ''),
                  child: const Text('Créer le ticket'),
                ),
              if (!ticket)
                FilledButton(
                  onPressed: () => _decide(id, 'appliquee', ''),
                  child: const Text('Appliquée'),
                ),
              OutlinedButton(
                onPressed: () => _decide(id, 'rejetee', ''),
                child: const Text('Rejeter'),
              ),
            ],
          ),
      ],
    );
  }
}
