import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/server.dart';

/// Membres invités (administrateur seul). Un membre a son propre espace : comptes, combats, stats, clé Claude.
Future<void> showMembresDialog(BuildContext context) =>
    showDialog(context: context, builder: (_) => const _MembresDialog());

class _MembresDialog extends StatefulWidget {
  const _MembresDialog();

  @override
  State<_MembresDialog> createState() => _MembresDialogState();
}

class _MembresDialogState extends State<_MembresDialog> {
  final _email = TextEditingController();
  final _busy = ValueNotifier(false);
  final _error = ValueNotifier<String?>(null);

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _set(String email, bool on) async {
    _busy.value = true;
    _error.value = null;
    try {
      await callServer('setMember', {'email': email, 'on': on});
      if (on) _email.clear();
    } on ServerException catch (e) {
      _error.value = e.message;
    } finally {
      _busy.value = false;
    }
  }

  Future<void> _remove(String email) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Retirer $email ?'),
        content: const Text(
          'Ce membre n\'aura plus accès à l\'app. Ses données sont gardées.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Retirer'),
          ),
        ],
      ),
    );
    if (ok == true) await _set(email, false);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Membres'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Chaque membre se connecte avec son compte Google et a son propre espace : '
              'ses comptes Leek Wars, ses combats, ses stats et sa clé Claude.',
            ),
            const SizedBox(height: 8),
            StreamBuilder(
              stream: FirebaseFirestore.instance
                  .collection('members')
                  .snapshots(),
              builder: (context, snap) {
                if (snap.hasError) return Text('Erreur : ${snap.error}');
                final docs = snap.data?.docs ?? [];
                if (docs.isEmpty) return const Text('Aucun membre invité.');
                return Column(
                  children: [
                    for (final d in docs)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(d.id),
                        trailing: IconButton(
                          tooltip: 'Retirer',
                          icon: const Icon(Icons.person_remove_outlined),
                          onPressed: () => _remove(d.id),
                        ),
                      ),
                  ],
                );
              },
            ),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Adresse Google à inviter',
              ),
            ),
            ValueListenableBuilder(
              valueListenable: _error,
              builder: (_, e, _) => e == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        e,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fermer'),
        ),
        ValueListenableBuilder(
          valueListenable: _busy,
          builder: (_, busy, _) => FilledButton(
            onPressed: busy
                ? null
                : () {
                    if (_email.text.trim().isNotEmpty) _set(_email.text, true);
                  },
            child: const Text('Inviter'),
          ),
        ),
      ],
    );
  }
}
