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
      if (key.isNotEmpty && mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(
          const SnackBar(content: Text('Clé Claude enregistrée.')),
        );
      }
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
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  initiallyExpanded: hint == null,
                  leading: const Icon(Icons.help_outline),
                  title: const Text('Comment créer ma clé ?'),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  children: const [_AideCle()],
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

/// Pas à pas de création d'une clé API Claude. Liens en texte sélectionnable (copiables sur mobile comme sur web).
class _AideCle extends StatelessWidget {
  const _AideCle();

  static const _etapes = [
    (
      'Ouvre la console Claude et connecte-toi (compte à créer la première fois). '
          'C\'est un compte distinct de l\'abonnement claude.ai, facturé à part.',
      'https://platform.claude.com',
    ),
    (
      'Ajoute du crédit : l\'API est prépayée. Quelques dollars suffisent, un décryptage coûte quelques centimes.',
      'https://platform.claude.com/settings/billing',
    ),
    (
      'Clique sur « Create Key », nomme-la (ex. kassleek-hq) et copie-la : elle commence par sk-ant- '
          'et ne s\'affiche qu\'une fois.',
      'https://platform.claude.com/settings/keys',
    ),
    (
      'Colle-la ci-dessous puis « Enregistrer ». L\'app la vérifie et n\'en garde que les 4 derniers caractères.',
      null,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, (texte, lien)) in _etapes.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${i + 1}. $texte'),
                if (lien != null) SelectableText(lien, style: small),
              ],
            ),
          ),
        Text(
          'Clé perdue ou exposée : supprime-la dans la console, crée-en une autre et enregistre-la ici.',
          style: small,
        ),
      ],
    );
  }
}
