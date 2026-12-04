import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/avatar.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../../core/update/release.dart';
import '../reglages/cle_claude_dialog.dart';
import '../reglages/depot_ia_dialog.dart';
import '../reglages/membres_dialog.dart';
import 'poireau_page.dart';

/// Comptes suivis, et leurs poireaux regroupés par équipe.
class ComptesPage extends StatefulWidget {
  const ComptesPage({super.key, required this.isAdmin});

  /// Administrateur : gère les membres ; dépôt d'IA par défaut Leekwars-AIs.
  final bool isAdmin;

  @override
  State<ComptesPage> createState() => _ComptesPageState();
}

class _ComptesPageState extends State<ComptesPage> {
  final _busy = ValueNotifier<bool>(false);

  /// Incrémenté par « Réessayer » : recrée les flux Firestore après une erreur.
  int _essai = 0;

  void _retry() => setState(() => _essai++);

  Future<void> _signOut() async {
    if (!kIsWeb) await GoogleSignIn.instance.signOut();
    await FirebaseAuth.instance.signOut();
  }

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
          PopupMenuButton<String>(
            onSelected: (v) => switch (v) {
              'cle' => showCleClaudeDialog(context),
              'depot' => showDepotIaDialog(context, isAdmin: widget.isAdmin),
              'membres' => showMembresDialog(context),
              'apk' => openApkDownload(),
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
              if (widget.isAdmin)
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
                enabled: false,
                child: ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: Text(versionLabel),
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
        label: const Text('Ajouter un compte'),
      ),
      body: StreamBuilder(
        key: ValueKey(_essai),
        stream: mine('accounts').snapshots(),
        builder: (context, accSnap) {
          if (accSnap.hasError) {
            return EtatErreur(
              'Lecture des comptes impossible.',
              detail: accSnap.error,
              onRetry: _retry,
            );
          }
          if (!accSnap.hasData) {
            return const EtatChargement(message: 'Chargement des comptes…');
          }
          final accounts = [...accSnap.data!.docs]
            ..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
          if (accounts.isEmpty) {
            return EtatVide(
              'Aucun compte suivi.',
              icon: Icons.person_add_alt,
              action: FilledButton.icon(
                onPressed: _addAccount,
                icon: const Icon(Icons.add),
                label: const Text('Ajouter un compte'),
              ),
            );
          }
          return StreamBuilder(
            key: ValueKey(_essai),
            stream: mine('leeks').snapshots(),
            builder: (context, leekSnap) {
              if (leekSnap.hasError) {
                return EtatErreur(
                  'Lecture des poireaux impossible.',
                  detail: leekSnap.error,
                  onRetry: _retry,
                );
              }
              final leeks = leekSnap.data?.docs ?? [];
              final tiles = [
                for (final a in accounts)
                  _AccountTile(
                    account: a.data(),
                    leeks: leeks
                        .where((l) => l['farmerId'] == a['farmerId'])
                        .map((l) => l.data())
                        .toList(),
                  ),
              ];
              final wide =
                  MediaQuery.sizeOf(context).width >= largeurDeuxColonnes;
              return ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: largeurLectureMax,
                      ),
                      child: wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (final col in [0, 1]) ...[
                                  if (col == 1) const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      children: [
                                        for (
                                          var i = col;
                                          i < tiles.length;
                                          i += 2
                                        )
                                          tiles[i],
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            )
                          : Column(children: tiles),
                    ),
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
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final error = account['lastError'] as String?;
    final synced = (account['syncedAt'] as Timestamp?)?.toDate();
    final team = account['teamName'] as String?;
    leeks.sort((a, b) => (b['level'] as int).compareTo(a['level'] as int));
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: scheme.surfaceContainerHigh,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${account['name']}',
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (team != null)
                      Text(
                        'équipe $team',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    if (account['talent'] != null)
                      TalentPastille(account['talent']),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  synced == null
                      ? 'Jamais synchronisé'
                      : 'Synchronisé le ${_fmt(synced)}',
                  style: text.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber, size: 18, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Dernière synchro en échec : $error',
                      style: TextStyle(color: scheme.error),
                    ),
                  ),
                ],
              ),
            ),
          for (final l in leeks)
            ListTile(
              leading: LeekAvatar(
                level: l['level'] as int?,
                skin: l['skin'],
                size: 40,
              ),
              title: Text(
                l['name'] as String,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('Niv. ${l['level']}'),
                    TalentPastille(l['talent']),
                    Text(
                      '${(l['weapons'] as List).length} arme(s), ${(l['chips'] as List).length} puce(s)',
                    ),
                    if (((l['capital'] as num?) ?? 0) > 0)
                      CapitalPastille(l['capital']),
                  ],
                ),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PoireauPage(leekId: l['id'] as int),
                ),
              ),
            ),
          _Inventaire(account: account),
        ],
      ),
    );
  }

  static String _fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} à ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

/// Inventaire du compte : armes et puces non équipées, avec quantité et niveau requis.
class _Inventaire extends StatelessWidget {
  const _Inventaire({required this.account});
  final Map<String, dynamic> account;

  @override
  Widget build(BuildContext context) {
    final inv = account['inventory'] as Map?;
    final error = account['inventoryError'] as String?;
    final weapons = (inv?['weapons'] as List?) ?? [];
    final chips = (inv?['chips'] as List?) ?? [];
    return ExpansionTile(
      leading: const Icon(Icons.inventory_2_outlined),
      title: Text(
        inv == null
            ? 'Inventaire'
            : 'Inventaire · ${weapons.length} arme(s), ${chips.length} puce(s)',
      ),
      subtitle: error == null
          ? null
          : Text(
              'Indisponible : $error',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ValueListenableBuilder(
          valueListenable: catalog,
          builder: (context, cat, _) {
            Widget group(String kind, List items) {
              if (items.isEmpty) {
                return Text(
                  kind == 'weapon'
                      ? 'Aucune arme libre.'
                      : 'Aucune puce libre.',
                );
              }
              final sorted = [...items.cast<Map>()]
                ..sort(
                  (a, b) =>
                      ((cat['${kind}_${a['template']}'] as Map?)?['level'] ?? 0)
                          .compareTo(
                            (cat['${kind}_${b['template']}']
                                    as Map?)?['level'] ??
                                0,
                          ),
                );
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final it in sorted)
                    Builder(
                      builder: (_) {
                        final c = cat['${kind}_${it['template']}'] as Map?;
                        final name =
                            c?['name'] as String? ?? '#${it['template']}';
                        final label = itemLabel(c, it['template']);
                        final q = it['quantity'] as int? ?? 1;
                        return Chip(
                          avatar: ItemImage(kind: kind, name: name, size: 24),
                          label: Text(
                            '$label${q > 1 ? ' ×$q' : ''}${c?['level'] == null ? '' : ' · niv ${c!['level']}'}',
                          ),
                        );
                      },
                    ),
                ],
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Armes', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 4),
                group('weapon', weapons),
                const SizedBox(height: 12),
                Text('Puces', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 4),
                group('chip', chips),
              ],
            );
          },
        ),
      ],
    );
  }
}
