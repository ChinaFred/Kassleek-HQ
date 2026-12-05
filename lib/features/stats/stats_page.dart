import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../reglages/cle_claude_dialog.dart';
import '../reglages/menu_compte.dart';
import 'stats.dart';
import 'stats_cartes.dart';

/// Statistiques en tableau de bord : filtres fixes (poireau, type, période), constats de Claude, puis 7 cartes qui
/// répondent chacune à une question. Calculs dans `stats.dart`, cartes dans `stats_cartes.dart`.
class StatsPage extends StatefulWidget {
  const StatsPage({super.key});

  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage> {
  final _leek = ValueNotifier<String?>(null); // null = tous les poireaux
  final _type = ValueNotifier<int>(0); // solo par défaut
  final _jours = ValueNotifier<int?>(30); // null = tout

  /// Incrémenté par « Réessayer » : recrée le flux Firestore après une erreur.
  int _essai = 0;

  @override
  void dispose() {
    _leek.dispose();
    _type.dispose();
    _jours.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Statistiques'),
        actions: const [MenuCompte()],
      ),
      body: StreamBuilder(
        key: ValueKey(_essai),
        stream: mine('fights').where('status', isEqualTo: 'done').snapshots(),
        builder: (context, snap) {
          if (snap.hasError) {
            return EtatErreur(
              'Lecture des combats impossible.',
              detail: snap.error,
              onRetry: () => setState(() => _essai++),
            );
          }
          if (!snap.hasData) {
            return const EtatChargement(message: 'Chargement des combats…');
          }
          // Combats de test (contexte 0) exclus.
          final all = snap.data!.docs
              .map((d) => d.data())
              .where((f) => f['context'] != 0)
              .toList();
          if (all.isEmpty) {
            return const EtatVide(
              'Aucun combat pour l\'instant : HQ range les combats toutes les deux heures, ou lance des combats depuis l\'app.',
            );
          }
          // Ordre alphabétique : il fixe aussi la couleur de chaque poireau.
          final tous = poireauxParCombats(all)..sort();
          return ListenableBuilder(
            listenable: Listenable.merge([_leek, _type, _jours, catalog]),
            builder: (context, _) {
              final leek = tous.contains(_leek.value) ? _leek.value : null;
              final fights = filtrer(
                all,
                type: _type.value,
                jours: _jours.value,
                leek: leek,
                now: DateTime.now(),
              );
              return _Tableau(
                fights: fights,
                tous: tous,
                leek: leek,
                type: _type.value,
                jours: _jours.value,
                catalog: catalog.value,
                filtres: _Filtres(
                  tous: tous,
                  leek: leek,
                  type: _type.value,
                  jours: _jours.value,
                  onLeek: (v) => _leek.value = v,
                  onType: (v) => _type.value = v,
                  onJours: (v) => _jours.value = v,
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Filtres fixes : poireau (puces), type (Solo / Fermier / Équipe), période (30 j / 90 j / Tout).
class _Filtres extends StatelessWidget {
  const _Filtres({
    required this.tous,
    required this.leek,
    required this.type,
    required this.jours,
    required this.onLeek,
    required this.onType,
    required this.onJours,
  });
  final List<String> tous;
  final String? leek;
  final int type;
  final int? jours;
  final ValueChanged<String?> onLeek;
  final ValueChanged<int> onType;
  final ValueChanged<int?> onJours;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ChoiceChip(
              label: const Text('Tous'),
              selected: leek == null,
              onSelected: (_) => onLeek(null),
            ),
            for (final l in tous)
              ChoiceChip(
                avatar: CircleAvatar(
                  backgroundColor: couleurPoireau(context, tous, l),
                  radius: 6,
                ),
                label: Text(l),
                selected: leek == l,
                onSelected: (_) => onLeek(l),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 0, label: Text('Solo')),
                ButtonSegment(value: 1, label: Text('Fermier')),
                ButtonSegment(value: 2, label: Text('Équipe')),
              ],
              selected: {type},
              onSelectionChanged: (s) => onType(s.first),
            ),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 30, label: Text('30 j')),
                ButtonSegment(value: 90, label: Text('90 j')),
                ButtonSegment(value: 0, label: Text('Tout')),
              ],
              selected: {jours ?? 0},
              onSelectionChanged: (s) => onJours(s.first == 0 ? null : s.first),
            ),
          ],
        ),
      ],
    );
  }
}

/// Constats de Claude puis les 7 cartes, sur une colonne (téléphone) ou deux (grand écran).
class _Tableau extends StatelessWidget {
  const _Tableau({
    required this.fights,
    required this.tous,
    required this.leek,
    required this.type,
    required this.jours,
    required this.catalog,
    required this.filtres,
  });
  final List<Map<String, dynamic>> fights;
  final List<String> tous;
  final String? leek;
  final int type;
  final int? jours;
  final Map<String, dynamic> catalog;
  final Widget filtres;

  @override
  Widget build(BuildContext context) {
    final constats = _ConstatsClaude(
      scope: leek ?? 'Tous les poireaux',
      filtres: {
        'type': typesCombat[type],
        'periode': jours == null ? 'tout' : '$jours jours',
      },
      vide: fights.isEmpty,
      resume: () => resumePourClaude(
        fights: fights,
        leek: leek,
        type: type,
        jours: jours,
        nomItem: (k) => itemLabel(catalog[k] as Map?, k),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= largeurDeuxColonnes;
        final cartes = fights.isEmpty
            ? <Widget>[
                EtatVide(
                  messageFiltreVide(type: type, jours: jours, leek: leek),
                  icon: Icons.filter_alt_off_outlined,
                ),
              ]
            : _cartes(wide);
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: largeurLectureMax),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                filtres,
                const SizedBox(height: 12),
                constats,
                const SizedBox(height: 8),
                ...cartes,
              ],
            ),
          ),
        );
      },
    );
  }

  List<Widget> _cartes(bool wide) {
    final c = [
      CarteProgression(fights: fights, leek: leek, tous: tous),
      CarteMontee(fights: fights, leek: leek, tous: tous),
      CarteVersions(fights: fights),
      CarteForts(fights: fights),
      CarteDefaites(fights: fights),
      CarteGaspillage(fights: fights, leek: leek),
      CarteEquipement(fights: fights, leek: leek, catalog: catalog),
    ];
    if (!wide) return c;
    // Deux colonnes : cartes 1 et 2 sur toute la largeur, les autres par paires.
    Widget paire(Widget a, Widget? b) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: a),
        const SizedBox(width: 12),
        Expanded(child: b ?? const SizedBox.shrink()),
      ],
    );
    return [
      c[0],
      c[1],
      paire(c[2], c[3]),
      paire(c[4], c[5]),
      paire(c[6], null),
    ];
  }
}

/// « Constats Claude » : dernier décryptage du périmètre (poireau ou « Tous les poireaux ») et bouton « Décrypter
/// avec Claude ». Un appel par clic, après confirmation du coût.
class _ConstatsClaude extends StatefulWidget {
  const _ConstatsClaude({
    required this.scope,
    required this.filtres,
    required this.resume,
    required this.vide,
  });

  final String scope;
  final Map<String, Object?> filtres;
  final Map<String, Object?> Function() resume;

  /// Aucun combat dans les filtres : rien à décrypter.
  final bool vide;

  @override
  State<_ConstatsClaude> createState() => _ConstatsClaudeState();
}

class _ConstatsClaudeState extends State<_ConstatsClaude> {
  final _busy = ValueNotifier(false);

  @override
  void dispose() {
    _busy.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final ok = await confirmerAppelClaude(
      context,
      title: 'Décrypter avec Claude ?',
      body:
          'Envoie le résumé des 7 cartes de « ${widget.scope} » (${widget.filtres['type']}, '
          '${widget.filtres['periode']}) à Claude (quelques centimes). Il en tire 3 constats au plus.',
      ok: 'Décrypter',
    );
    if (!ok || !mounted) return;
    _busy.value = true;
    try {
      await callServer('explainStats', {
        'scope': widget.scope,
        'filtres': widget.filtres,
        'series': widget.resume(),
      }, const Duration(minutes: 5));
    } on ServerException catch (e) {
      // Déjà journalisée par callServer.
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (e, s) {
      // Résumé des cartes incalculable : journalisé et affiché.
      debugPrint('Résumé pour Claude impossible : $e\n$s');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Résumé des statistiques incalculable.'),
          ),
        );
      }
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder(
      // Pas de tri côté serveur (pas d'index composite) : peu d'analyses par périmètre.
      stream: mine('analyses')
          .where('scope', isEqualTo: widget.scope)
          .snapshots(),
      builder: (context, snap) {
        int at(Map d) =>
            (d['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;
        final docs = [...?snap.data?.docs.map((d) => d.data())]
          ..sort((a, b) => at(b).compareTo(at(a)));
        final last = docs.firstOrNull;
        final date = (last?['createdAt'] as Timestamp?)?.toDate().toLocal();
        final constats = constatsDe(last);
        final f = last?['filters'] as Map?;
        final Widget corps;
        if (snap.hasError) {
          corps = EtatErreur(
            'Lecture des décryptages impossible.',
            detail: snap.error,
          );
        } else if (last != null && constats == null) {
          corps = const Text('Ancien décryptage : relance-le.');
        } else if (constats == null || constats.isEmpty) {
          corps = const Text(
            'Aucun constat. Décrypte tes combats pour obtenir 3 pistes.',
          );
        } else {
          corps = LayoutBuilder(
            builder: (context, box) {
              final cartes = [for (final c in constats) _CarteConstat(c)];
              if (box.maxWidth >= largeurDeuxColonnes) {
                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, c) in cartes.indexed) ...[
                        if (i > 0) const SizedBox(width: 8),
                        Expanded(child: c),
                      ],
                    ],
                  ),
                );
              }
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, c) in cartes.indexed) ...[
                        if (i > 0) const SizedBox(width: 8),
                        SizedBox(width: 280, child: c),
                      ],
                    ],
                  ),
                ),
              );
            },
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    date == null
                        ? 'Constats Claude'
                        : 'Constats Claude du ${date.day}/${date.month}',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: _busy,
                  builder: (_, busy, _) => FilledButton.tonalIcon(
                    onPressed: busy || widget.vide ? null : _run,
                    icon: busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_awesome),
                    label: Text(busy ? 'Analyse…' : 'Décrypter avec Claude'),
                  ),
                ),
              ],
            ),
            if (constats != null && constats.isNotEmpty && f != null)
              Text(
                'Sur les combats ${f['type'] ?? '?'}, ${f['periode'] ?? '?'}.',
                style: theme.textTheme.bodySmall,
              ),
            const SizedBox(height: 8),
            corps,
          ],
        );
      },
    );
  }
}

/// Un constat : chiffre en gras, texte, pastille de confiance, action proposée.
class _CarteConstat extends StatelessWidget {
  const _CarteConstat(this.c);
  final Constat c;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final (label, color) = switch (c.confiance) {
      'forte' => ('confiance forte', lw.winText),
      'moyenne' => ('confiance moyenne', lw.gold),
      _ => ('indice', theme.colorScheme.onSurfaceVariant),
    };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Pastille(label, color: color),
                const Spacer(),
                if (c.cible != 'aucune')
                  Icon(
                    c.cible == 'equipement'
                        ? Icons.shield_outlined
                        : Icons.timeline,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text.rich(
              TextSpan(
                children: [
                  if (c.chiffre.isNotEmpty)
                    TextSpan(
                      text: '${c.chiffre} ',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  TextSpan(text: c.texte),
                ],
              ),
              style: theme.textTheme.bodyMedium,
            ),
            if (c.action.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '→ ${c.action}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
