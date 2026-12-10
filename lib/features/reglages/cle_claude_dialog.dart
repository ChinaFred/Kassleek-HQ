import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/server.dart';

/// Clé API Claude de l'utilisateur connecté : chacun paie ses propres appels à Claude.
/// La clé part au serveur, qui la vérifie et la chiffre ; l'app ne la garde pas et ne peut plus la relire.
Future<void> showCleClaudeDialog(BuildContext context) =>
    showDialog(context: context, builder: (_) => const _CleClaudeDialog());

/// Confirmation avant un appel facturé à Claude : annonce 1 appel sur la clé de l'utilisateur et le compteur du jour
/// (`users/{uid}.claudeUsage`, recopié par le serveur à chaque appel). Sans clé : le message du serveur, avec un
/// bouton vers la saisie. Rend `true` si l'utilisateur confirme.
Future<bool> confirmerAppelClaude(
  BuildContext context, {
  required String title,
  required String body,
  required String ok,
}) async {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  Map<String, dynamic>? user;
  try {
    user = (await FirebaseFirestore.instance.doc('users/$uid').get()).data();
  } on FirebaseException catch (e) {
    debugPrint('Profil Claude illisible : ${e.code} ${e.message}');
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Lecture de ta clé Claude impossible : ${e.code}'),
        ),
      );
    }
    return false;
  }
  if (!context.mounted) return false;
  final hint = user?['claudeKeyHint'] as String?;
  if (hint == null) {
    final saisir = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Aucune clé Claude'),
        content: const Text(
          'Aucune clé Claude : ajoute la tienne (menu ⋮ › Ma clé API Claude).',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Fermer'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Saisir ma clé'),
          ),
        ],
      ),
    );
    if (saisir == true && context.mounted) await showCleClaudeDialog(context);
    return false;
  }
  final u = user?['claudeUsage'] as Map?;
  final today = DateTime.now().toUtc().toIso8601String().substring(0, 10);
  final calls = u?['day'] == today ? (u?['calls'] as num?)?.toInt() ?? 0 : 0;
  final cap = (u?['cap'] as num?)?.toInt();
  final compteur = cap == null
      ? 'Aucun appel compté aujourd\'hui.'
      : 'Aujourd\'hui : $calls / $cap appels.';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(
        '$body\n\n1 appel facturé sur ta clé Claude ($hint). $compteur',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Annuler'),
        ),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
      ],
    ),
  );
  return confirmed == true;
}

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

  Future<void> _supprimer(String hint) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Supprimer ta clé Claude ?'),
        content: Text(
          'La clé $hint sera effacée du serveur : les appels à Claude seront désactivés pour toi '
          'jusqu\'à ce que tu en enregistres une. Elle reste valide dans la console Claude.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Supprimer la clé'),
          ),
        ],
      ),
    );
    if (ok == true) await _save('');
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
                      ? 'Aucune clé enregistrée : les appels à Claude sont désactivé pour toi.'
                      : 'Clé enregistrée : $hint. Tes appels à Claude sont facturés sur ton compte Claude.',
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
                      onPressed: () => _supprimer(hint),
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
      'Ajoute du crédit : l\'API est prépayée. Quelques dollars suffisent, un appel à Claude coûte quelques centimes.',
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
