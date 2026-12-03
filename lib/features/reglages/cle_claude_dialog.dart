import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/server.dart';

/// Clé API Claude de l'utilisateur connecté : chacun paie ses propres décryptages.
/// La clé part au serveur, qui la vérifie et la chiffre ; l'app ne la garde pas et ne peut plus la relire.
Future<void> showCleClaudeDialog(BuildContext context) =>
    showDialog(context: context, builder: (_) => const _CleClaudeDialog());

class _CleClaudeDialog extends StatefulWidget {
  const _CleClaudeDialog();

  @override
  State<_CleClaudeDialog> createState() => _CleClaudeDialogState();
}

class _CleClaudeDialogState extends State<_CleClaudeDialog> {
  final _key = TextEditingController();
  final _busy = ValueNotifier(false);
  final _error = ValueNotifier<String?>(null);

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _save(String key) async {
    _busy.value = true;
    _error.value = null;
    try {
      await callServer('setClaudeKey', {'key': key});
      _key.clear();
    } on ServerException catch (e) {
      _error.value = e.message;
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return AlertDialog(
      title: const Text('Ma clé API Claude'),
      content: SizedBox(
        width: 420,
        child: StreamBuilder(
          stream: FirebaseFirestore.instance.doc('users/$uid').snapshots(),
          builder: (context, snap) {
            final hint = snap.data?.data()?['claudeKeyHint'] as String?;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hint == null
                      ? 'Aucune clé enregistrée : le décryptage par Claude est désactivé pour toi.'
                      : 'Clé enregistrée : $hint. Tes décryptages sont facturés sur ton compte Claude.',
                ),
                const SizedBox(height: 12),
                const SelectableText(
                  'Créer une clé : https://platform.claude.com/settings/keys',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _key,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: hint == null
                        ? 'Clé (sk-ant-…)'
                        : 'Nouvelle clé (sk-ant-…)',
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
                if (hint != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => _save(''),
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Supprimer ma clé'),
                    ),
                  ),
              ],
            );
          },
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
                    if (_key.text.trim().isNotEmpty) _save(_key.text);
                  },
            child: Text(busy ? 'Vérification…' : 'Enregistrer'),
          ),
        ),
      ],
    );
  }
}
