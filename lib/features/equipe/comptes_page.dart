import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/server.dart';
import '../combats/combats_page.dart';
import '../deploiement/deploiement_page.dart';
import '../reglages/cle_claude_dialog.dart';
import '../reglages/membres_dialog.dart';
import '../stats/stats_page.dart';
import 'poireau_page.dart';

/// Comptes suivis, et leurs poireaux regroupés par équipe.
class ComptesPage extends StatefulWidget {
  const ComptesPage({super.key, required this.isAdmin});

  /// Administrateur : gère les membres et redéploie les IA.
  final bool isAdmin;

  @override
  State<ComptesPage> createState() => _ComptesPageState();
}

class _ComptesPageState extends State<ComptesPage> {
  final _busy = ValueNotifier<bool>(false);

  Future<void> _run(Future<String> Function() action) async {
    _busy.value = true;
    try {
      final msg = await action();
      _snack(msg);
    } on ServerException catch (e) {
      _snack('Erreur : $e');
    } finally {
      _busy.value = false;
    }
  }

  void _snack(String msg) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Future<void> _sync() => _run(() async {
    final r = await callServer('syncAccounts') as Map;
    final failed = (r['failed'] as List).join(', ');
    return 'Synchro : ${r['ok']} compte(s) à jour${failed.isEmpty ? '' : ' — en échec : $failed'}';
  });

  Future<void> _addAccount() async {
    final login = TextEditingController();
    final password = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ajouter un compte Leek Wars'),
        content: AutofillGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: login,
                autofillHints: const [AutofillHints.username],
                decoration: const InputDecoration(
                  labelText: 'Identifiant ou e-mail',
                ),
              ),
              TextField(
                controller: password,
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                decoration: const InputDecoration(
                  labelText: 'Mot de passe',
                  helperText: 'Vérifié par Leek Wars, puis stocké chiffré côté serveur.',
                ),
                onSubmitted: (_) => Navigator.pop(ctx, true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Ajouter'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (login.text.trim().isEmpty || password.text.isEmpty) {
      _snack('Identifiant et mot de passe requis.');
      return;
    }
    await _run(() async {
      final r = await callServer('addAccount', {
        'login': login.text.trim(),
        'password': password.text,
      }) as Map;
      return 'Compte ${r['name']} ajouté. Lance une synchro pour charger ses poireaux.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("Kass'leek HQ"),
        actions: [
          ValueListenableBuilder(
            valueListenable: _busy,
            builder: (_, busy, _) => IconButton(
              tooltip: 'Synchroniser avec Leek Wars',
              onPressed: busy ? null : _sync,
              icon: busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync),
            ),
          ),
          for (final (tip, icon, page) in [
            ('Combats', Icons.sports_kabaddi, const CombatsPage()),
            ('Statistiques', Icons.insights, const StatsPage()),
            if (widget.isAdmin)
              (
                'Déploiement des IA',
                Icons.rocket_launch,
                const DeploiementPage(),
              ),
          ])
            IconButton(
              tooltip: tip,
              icon: Icon(icon),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => page),
              ),
            ),
          PopupMenuButton<String>(
            onSelected: (v) => switch (v) {
              'cle' => showCleClaudeDialog(context),
              'membres' => showMembresDialog(context),
              _ => FirebaseAuth.instance.signOut(),
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'cle',
                child: ListTile(
                  leading: Icon(Icons.key),
                  title: Text('Ma clé API Claude'),
                ),
              ),
              if (widget.isAdmin)
                const PopupMenuItem(
                  value: 'membres',
                  child: ListTile(
                    leading: Icon(Icons.group),
                    title: Text('Membres'),
                  ),
                ),
              PopupMenuItem(
                value: 'sortie',
                child: ListTile(
                  leading: const Icon(Icons.logout),
                  title: Text(
                    'Se déconnecter (${FirebaseAuth.instance.currentUser?.email ?? ''})',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addAccount,
        icon: const Icon(Icons.add),
        label: const Text('Compte'),
      ),
      body: StreamBuilder(
        stream: mine('accounts').snapshots(),
        builder: (context, accSnap) {
          if (accSnap.hasError) {
            return Center(
              child: Text('Erreur de lecture des comptes : ${accSnap.error}'),
            );
          }
          if (!accSnap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final accounts = [...accSnap.data!.docs]
            ..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
          if (accounts.isEmpty) {
            return const Center(
              child: Text(
                'Aucun compte suivi. Ajoute un compte avec le bouton « Compte ».',
              ),
            );
          }
          return StreamBuilder(
            stream: mine('leeks').snapshots(),
            builder: (context, leekSnap) {
              if (leekSnap.hasError) {
                return Center(
                  child: Text(
                    'Erreur de lecture des poireaux : ${leekSnap.error}',
                  ),
                );
              }
              final leeks = leekSnap.data?.docs ?? [];
              return ListView(
                padding: const EdgeInsets.only(bottom: 88),
                children: [
                  for (final a in accounts)
                    _AccountTile(
                      account: a.data(),
                      leeks: leeks
                          .where((l) => l['farmerId'] == a['farmerId'])
                          .map((l) => l.data())
                          .toList(),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _AccountTile extends StatelessWidget {
  const _AccountTile({required this.account, required this.leeks});
  final Map<String, dynamic> account;
  final List<Map<String, dynamic>> leeks;

  @override
  Widget build(BuildContext context) {
    final error = account['lastError'] as String?;
    final synced = (account['syncedAt'] as Timestamp?)?.toDate();
    final team = account['teamName'] as String?;
    leeks.sort((a, b) => (b['level'] as int).compareTo(a['level'] as int));
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            title: Text(
              '${account['name']}${team == null ? '' : ' — équipe $team'}',
            ),
            subtitle: Text(
              synced == null
                  ? 'Jamais synchronisé'
                  : 'Synchronisé le ${_fmt(synced)} · talent ${account['talent']}',
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Dernière synchro en échec : $error',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          for (final l in leeks)
            ListTile(
              dense: true,
              leading: const Icon(Icons.eco),
              title: Text(l['name'] as String),
              subtitle: Text(
                'Niveau ${l['level']} · talent ${l['talent']} · ${(l['weapons'] as List).length} arme(s), ${(l['chips'] as List).length} puce(s)',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PoireauPage(leekId: l['id'] as int),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} à ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}
