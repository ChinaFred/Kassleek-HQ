import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/server.dart';

/// Dépôt GitHub des IA de l'utilisateur et son jeton : déploiement, code lu par les recommandations, tickets.
/// Le jeton part au serveur, qui le vérifie et le chiffre ; l'app ne le garde pas et ne peut plus le relire.
Future<void> showDepotIaDialog(BuildContext context, {required bool isAdmin}) =>
    showDialog(
      context: context,
      builder: (_) => _DepotIaDialog(isAdmin: isAdmin),
    );

class _DepotIaDialog extends StatefulWidget {
  const _DepotIaDialog({required this.isAdmin});
  final bool isAdmin;

  @override
  State<_DepotIaDialog> createState() => _DepotIaDialogState();
}

class _DepotIaDialogState extends State<_DepotIaDialog> {
  final _repo = TextEditingController();
  final _token = TextEditingController();
  final _busy = ValueNotifier(false);
  final _error = ValueNotifier<String?>(null);

  @override
  void dispose() {
    _repo.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _save(String repo, String token) async {
    _busy.value = true;
    _error.value = null;
    try {
      final r = await callServer('setGithubRepo', {
        'repo': repo,
        'token': token,
      }) as Map;
      _token.clear();
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              r['repo'] == null
                  ? 'Dépôt d\'IA retiré.'
                  : 'Dépôt ${r['repo']} enregistré.',
            ),
          ),
        );
      }
    } on ServerException catch (e) {
      _error.value = e.message;
    } finally {
      _busy.value = false;
    }
  }

  Future<void> _retirer(String repo) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          widget.isAdmin
              ? 'Revenir au dépôt par défaut ?'
              : 'Retirer le dépôt $repo ?',
        ),
        content: Text(
          widget.isAdmin
              ? 'Le dépôt $repo et son jeton seront oubliés : HQ repassera par ChinaFred/Leekwars-AIs. '
                    'Pour y revenir, il faudra ressaisir le dépôt et un jeton.'
              : 'Le dépôt $repo et son jeton seront oubliés : déploiement des IA et tickets désactivés '
                    'pour toi. Pour y revenir, il faudra ressaisir le dépôt et un jeton.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(
              widget.isAdmin ? 'Revenir au défaut' : 'Retirer le dépôt',
            ),
          ),
        ],
      ),
    );
    if (ok == true) await _save('', '');
  }

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return AlertDialog(
      title: const Text("Mon dépôt d'IA"),
      content: SizedBox(
        width: 460,
        child: StreamBuilder(
          stream: FirebaseFirestore.instance.doc('users/$uid').snapshots(),
          builder: (context, snap) {
            final repo = snap.data?.data()?['githubRepo'] as String?;
            final hint = snap.data?.data()?['githubTokenHint'] as String?;
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    repo != null
                        ? 'Dépôt : $repo (jeton $hint). Le déploiement, les recommandations de profil et de répliques, '
                              'et les tickets passent par ce dépôt.'
                        : widget.isAdmin
                        ? 'Par défaut : ChinaFred/Leekwars-AIs, avec le jeton du serveur. Choisis un autre dépôt pour le remplacer.'
                        : 'Aucun dépôt : le déploiement des IA et les tickets sont désactivés pour toi.',
                  ),
                  const SizedBox(height: 12),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    initiallyExpanded: repo == null && !widget.isAdmin,
                    leading: const Icon(Icons.help_outline),
                    title: const Text('Comment préparer mon dépôt ?'),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    childrenPadding: const EdgeInsets.only(bottom: 8),
                    children: const [_AideDepot()],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _repo,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Dépôt (propriétaire/nom)',
                      hintText: repo ?? 'mon-compte/Leekwars-AIs',
                    ),
                  ),
                  TextField(
                    controller: _token,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'Jeton GitHub (github_pat_…)',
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
                  if (repo != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => _retirer(repo),
                        icon: const Icon(Icons.delete_outline),
                        label: Text(
                          widget.isAdmin
                              ? 'Revenir au dépôt par défaut'
                              : 'Retirer ce dépôt',
                        ),
                      ),
                    ),
                ],
              ),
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
                    final repo = _repo.text.trim();
                    final token = _token.text.trim();
                    if (repo.isEmpty || token.isEmpty) {
                      _error.value = 'Dépôt et jeton requis.';
                    } else {
                      _save(repo, token);
                    }
                  },
            child: Text(busy ? 'Vérification…' : 'Enregistrer'),
          ),
        ),
      ],
    );
  }
}

/// Pas à pas : dépôt d'IA, secrets Leek Wars sur GitHub, jeton pour l'app. Détail : docs/manuel-depot-ia.md.
class _AideDepot extends StatelessWidget {
  const _AideDepot();

  static const _etapes = [
    (
      'Crée ton dépôt d\'IA : sur GitHub, « Fork » du dépôt modèle (public). Ton dépôt doit garder '
          'le workflow .github/workflows/deploy-leek.yml.',
      'https://github.com/ChinaFred/Leekwars-AIs/fork',
    ),
    (
      'Active les Actions du fork : onglet « Actions » de ton dépôt › « I understand my workflows, enable them ».',
      null,
    ),
    (
      'Ajoute les secrets Leek Wars de ton dépôt : Settings › Secrets and variables › Actions › '
          '« New repository secret ». LEEKWARS_LOGIN et LEEKWARS_PASSWORD (compte principal). '
          'Optionnel : LEEKWARS_ACCOUNTS, autres comptes, au format '
          '[{"login":"…","password":"…"}]. Sans mot de passe : LEEKWARS_API_KEY seule '
          '(met à jour les IA existantes, n\'en crée aucune).',
      null,
    ),
    (
      'Crée un jeton à grain fin : « Generate new token », Repository access › Only select repositories › '
          'ton dépôt. Permissions du dépôt : Actions (Read and write), Contents (Read-only), '
          'Issues (Read and write). Metadata (Read-only) est ajouté d\'office.',
      'https://github.com/settings/personal-access-tokens/new',
    ),
    (
      'Saisis ci-dessous ton dépôt (ex. mon-compte/Leekwars-AIs) et le jeton (github_pat_…), puis « Enregistrer ». '
          'L\'app vérifie qu\'il ouvre le dépôt et son workflow, et n\'en garde que les 4 derniers caractères.',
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
          'Les mots de passe Leek Wars restent dans les secrets de ton dépôt GitHub : l\'app ne les voit pas. '
          'Jeton expiré ou exposé : supprime-le sur GitHub, crées-en un autre et enregistre-le ici.',
          style: small,
        ),
      ],
    );
  }
}
