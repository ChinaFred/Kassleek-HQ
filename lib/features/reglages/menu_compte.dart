import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/update/release.dart';
import 'cle_claude_dialog.dart';
import 'depot_ia_dialog.dart';
import 'membres_dialog.dart';
import 'notes_version.dart';
import 'synchro.dart';

/// Bouton de synchro avec Leek Wars ([BoutonSynchro]) puis menu du compte connecté, présents dans la barre de chaque écran : photo du compte Google (repli sur son
/// initiale), clé Claude, dépôt d'IA, membres (administrateur), APK, version, déconnexion.
class MenuCompte extends StatelessWidget {
  const MenuCompte({super.key});

  static Future<void> _signOut() async {
    if (!kIsWeb) await GoogleSignIn.instance.signOut();
    await FirebaseAuth.instance.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    // Jeton en cache : pas d'appel réseau, sauf s'il a expiré.
    return FutureBuilder(
      future: user?.getIdTokenResult(),
      builder: (context, snap) {
        final isAdmin = snap.data?.claims?['admin'] == true;
        final menu = PopupMenuButton<String>(
          tooltip: user?.email ?? 'Compte',
          onSelected: (v) => switch (v) {
            'cle' => showCleClaudeDialog(context),
            'depot' => showDepotIaDialog(context, isAdmin: isAdmin),
            'membres' => showMembresDialog(context),
            'apk' => openApkDownload(),
            'notes' => showNotesVersion(context),
            _ => _signOut(),
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: 'cle',
              child: ListTile(
                leading: Icon(Icons.key),
                title: Text('Ma clé API Claude'),
              ),
            ),
            const PopupMenuItem(
              value: 'depot',
              child: ListTile(
                leading: Icon(Icons.source_outlined),
                title: Text("Mon dépôt d'IA"),
              ),
            ),
            if (isAdmin)
              const PopupMenuItem(
                value: 'membres',
                child: ListTile(
                  leading: Icon(Icons.group),
                  title: Text('Membres'),
                ),
              ),
            if (canOfferApkDownload)
              const PopupMenuItem(
                value: 'apk',
                child: ListTile(
                  leading: Icon(Icons.android),
                  title: Text("Télécharger l'app Android"),
                ),
              ),
            PopupMenuItem(
              value: 'notes',
              child: ListTile(
                leading: const Icon(Icons.info_outline),
                title: Text(versionLabel),
                subtitle: const Text('Nouveautés'),
              ),
            ),
            PopupMenuItem(
              value: 'sortie',
              child: ListTile(
                leading: const Icon(Icons.logout),
                title: Text('Se déconnecter (${user?.email ?? ''})'),
              ),
            ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: _Photo(user),
          ),
        );
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [const BoutonSynchro(), menu],
        );
      },
    );
  }
}

class _Photo extends StatelessWidget {
  const _Photo(this.user);
  final User? user;

  @override
  Widget build(BuildContext context) {
    final name = user?.displayName ?? user?.email ?? '?';
    final initial = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    final url = user?.photoURL;
    return CircleAvatar(
      radius: 16,
      foregroundImage: url == null ? null : NetworkImage(url),
      // Photo illisible : l'initiale reste affichée, sans erreur visible.
      onForegroundImageError: url == null ? null : (_, _) {},
      child: Text(initial),
    );
  }
}
