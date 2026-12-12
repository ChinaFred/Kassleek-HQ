import 'dart:math' as math;

import '../../core/icones.dart';
import '../../core/versions.dart';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/items.dart';
import '../../core/pastilles.dart';
import '../../core/theme.dart';
import 'analyse_combat_page.dart';
import 'indicateurs.dart';
import 'lecteur_combat_page.dart';

const _types = {0: 'solo', 1: 'fermier', 2: 'équipe', 3: 'battle royale'};

/// Une ligne de combat : barre et fond de la couleur du résultat, camps, durée, date, indicateurs s'il y en a
/// (ceux de `leekName`, sinon de notre premier poireau). Un appui ouvre le détail, ou lance `onTap` s'il est donné. Un
/// combat analysé (`combatAnalyse`) porte la pastille « Analysé » et un bouton qui ouvre son analyse rangée.
class FightTile extends StatelessWidget {
  const FightTile(this.f, {super.key, this.leekName, this.onTap});
  final Map<String, dynamic> f;
  final String? leekName;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    final done = f['status'] == 'done';
    final analyse = done && combatAnalyse(f);
    final coupures = done ? coupuresCombat(f) : null;
    final style = lw.result(f['result']);
    final (icon, label) = done
        ? resultLabel(f['result'])
        : (Icons.hourglass_top, 'En cours');
    final bar = done ? style.color : scheme.outline;
    final textColor = done ? style.text : scheme.onSurfaceVariant;
    String side(List? l) => (l ?? [])
        .map(
          (x) =>
              '${x['name']} (niv ${x['level']}, talent ${x['talent'] ?? '?'})',
        )
        .join(', ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: done ? style.background : scheme.surfaceContainerLowest,
        child: InkWell(
          onTap: done
              ? onTap ??
                    () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      showDragHandle: true,
                      builder: (_) => FightDetail(f),
                    )
              : null,
          child: Container(
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: bar, width: 4)),
            ),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Row(
              children: [
                Icon(icon, color: textColor, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Wrap : sur un écran étroit, les pastilles passent à la ligne au lieu de déborder.
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            label,
                            style: TextStyle(
                              color: textColor,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (f['test'] == true) const Pastille('Test'),
                          if (analyse)
                            Pastille('Analysé', color: scheme.primary),
                          if (coupures != null)
                            Pastille(
                              '${coupures.jeu} coupure${coupures.jeu > 1 ? 's' : ''}',
                              color: coupures.jeu > 0 ? scheme.error : null,
                            ),
                          // Toujours affichées, même à 0 : coupures, cartes de danger partielles, recherches écourtées.
                          if (coupures?.danger case final danger?)
                            Tooltip(
                              message: 'Tours où la carte de danger n\'a pas pu être calculée en entier (garde-fou des opérations).',
                              child: Pastille(
                                '$danger carte${danger > 1 ? 's' : ''} de danger partielle${danger > 1 ? 's' : ''}',
                              ),
                            ),
                          if (coupures != null)
                            Pastille(
                              '${coupures.ecourtees} recherche${coupures.ecourtees > 1 ? 's' : ''} '
                              'écourtée${coupures.ecourtees > 1 ? 's' : ''}',
                            ),
                        ],
                      ),
                      if (done)
                        Text(
                          'Nous : ${side(f['us'] as List?)} — contre : ${side(f['them'] as List?)}',
                        )
                      else
                        Text('${f['leekName']} · combat ${f['id']}'),
                      Text(
                        [
                          if (done) '${f['duration'] ?? '?'} tours',
                          if (done) ?gainsCombat(f),
                          if (done) _date(f['date']),
                        ].where((s) => s.isNotEmpty).join(' · '),
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                      if (done) IndicateursLigne(f, leekName: leekName),
                    ],
                  ),
                ),
                if (analyse)
                  IconButton(
                    tooltip: 'Voir l\'analyse du combat',
                    icon: const Icon(HqIcons.analyseCombat),
                    onPressed: () => ouvrirAnalyseCombat(context, f),
                  ),
                if (lecteurPossible(f))
                  IconButton(
                    tooltip: 'Voir le combat',
                    icon: const Icon(HqIcons.voirCombat),
                    onPressed: () => ouvrirLecteurCombat(context, f),
                  ),
                if (done && f['id'] != null)
                  IconButton(
                    tooltip: 'Voir le combat sur Leek Wars',
                    icon: const Icon(HqIcons.voirSurLeekWars),
                    onPressed: () => openFight(context, f['id']),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Ouvre la page « Analyse du combat » d'un combat (analyse rangée lue sans la relancer, sinon analysée).
void ouvrirAnalyseCombat(BuildContext context, Map f) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ValueListenableBuilder(
          valueListenable: catalog,
          builder: (_, cat, _) => AnalyseCombatPage(f, catalog: cat),
        ),
      ),
    );

/// Coupures d'un combat, lues dans son rapport : coupures du jeu (`gameCuts`, un tour perdu chacune, en rouge) et
/// recherches écourtées (`searchCuts`, l'IA tient son budget, normal). Null sans rapport qui distingue les deux (combat
/// non analysé, ou rapport d'avant la distinction).
/// `danger` : tours à carte de danger partielle (`threatPartial`), null pour un rapport d'avant ce relevé.
({int jeu, int ecourtees, int? danger})? coupuresCombat(Map f) {
  final r = f['fightReport'];
  if (r is! Map || r['gameCuts'] is! List) return null;
  int total(Object? list) => ((list as List?) ?? const []).fold<int>(
    0,
    (n, e) => n + (((e is Map ? e['count'] : null) as num?)?.toInt() ?? 1),
  );
  return (
    jeu: (r['gameCuts'] as List).length,
    ecourtees: total(r['searchCuts']),
    danger: r['threatPartial'] is List ? total(r['threatPartial']) : null,
  );
}

/// Le lecteur sait lire ce combat : terminé et identifié (`fightForPlayer` lit aussi les combats de test, `test: true`).
bool lecteurPossible(Map f) => f['status'] == 'done' && f['id'] != null;

/// Ouvre le combat dans le lecteur officiel, sans passer par l'analyse.
void ouvrirLecteurCombat(BuildContext context, Map f) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => LecteurCombatPage(f)));

/// Ouvre la page du combat sur leekwars.com (navigateur ou onglet).
Future<void> openFight(BuildContext context, Object id) async {
  final messenger = ScaffoldMessenger.of(context);
  final ok = await launchUrl(
    Uri.parse('https://leekwars.com/fight/$id'),
    mode: LaunchMode.externalApplication,
  );
  if (!ok) {
    messenger.showSnackBar(
      const SnackBar(content: Text('Impossible d\'ouvrir le combat.')),
    );
  }
}

/// Icône et libellé d'un résultat de combat (`win`, `loss`, autre = nul).
(IconData, String) resultLabel(Object? result) => switch (result) {
  'win' => (Icons.emoji_events, 'Victoire'),
  'loss' => (Icons.close, 'Défaite'),
  _ => (HqIcons.nul, 'Nul'),
};

String _date(Object? unix) {
  if (unix is! num) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(unix.toInt() * 1000).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)} ${two(d.hour)}h${two(d.minute)}';
}

/// Détail d'un combat, sans rejeu : les deux camps avec niveau, talent avant combat, caractéristiques et
/// équipement au moment du combat, et l'adresse du combat sur Leek Wars.
class FightDetail extends StatelessWidget {
  const FightDetail(this.f, {super.key});
  final Map<String, dynamic> f;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final (icon, label) = resultLabel(f['result']);
    final color = lw.result(f['result']).text;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      maxChildSize: 0.95,
      builder: (context, scroll) => ValueListenableBuilder(
        valueListenable: catalog,
        builder: (context, cat, _) {
          final us = ((f['us'] as List?) ?? []).cast<Map>();
          final them = ((f['them'] as List?) ?? []).cast<Map>();
          final version = f['aiVersion'] as Map?;
          return ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Row(
                children: [
                  Icon(icon, color: color),
                  const SizedBox(width: 8),
                  Text(label, style: theme.textTheme.titleLarge),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                [
                  _types[f['type']] ?? 'type ${f['type']}',
                  if (f['duration'] != null) '${f['duration']} tours',
                  _date(f['date']),
                ].where((s) => s.isNotEmpty).join(' · '),
              ),
              if (version != null)
                Text(
                  'IA : ${versionIa(version)}',
                  style: theme.textTheme.bodySmall,
                ),
              SelectableText(
                'https://leekwars.com/fight/${f['id']}',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Text('Nous', style: theme.textTheme.titleMedium),
              for (final x in us) FicheCombattant(x),
              const SizedBox(height: 12),
              Text('Adversaires', style: theme.textTheme.titleMedium),
              for (final x in them) FicheCombattant(x),
              const SizedBox(height: 12),
              Text('Analyse', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              AnalyseCombat(f, catalog: cat),
            ],
          );
        },
      ),
    );
  }
}

/// Fiche d'un poireau au moment d'un combat (`us`/`them` du combat) : niveau, talent avant combat, caractéristiques et
/// équipement. Utilisée par le détail du combat et par son analyse.
class FicheCombattant extends StatelessWidget {
  const FicheCombattant(this.x, {super.key});
  final Map x;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lw = LwColors.of(context);
    return ValueListenableBuilder(
      valueListenable: catalog,
      builder: (context, cat, _) {
        Widget items(Map eq, String kind) {
          final ids = (eq['${kind}s'] as List?) ?? [];
          if (ids.isEmpty) {
            return Text(kind == 'weapon' ? 'Aucune arme.' : 'Aucune puce.');
          }
          return Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final i in ids)
                ItemImage(
                  kind: kind,
                  name:
                      (cat['${kind}_$i'] as Map?)?['name'] as String? ?? '#$i',
                  size: 32,
                ),
            ],
          );
        }

        final stats = (x['stats'] as Map?) ?? {};
        final eq = x['equipment'] as Map?;
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${x['name']} · niveau ${x['level']} · talent ${x['talent'] ?? '?'}',
                  style: theme.textTheme.titleSmall,
                ),
                if (gainsPoireau(x) case final gains?)
                  Text(gains, style: theme.textTheme.bodySmall),
                if (stats.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        for (final k in statLabels.keys)
                          if (stats[k] != null)
                            Tooltip(
                              message: statLabels[k]!,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  StatIcon(k, size: 18),
                                  const SizedBox(width: 4),
                                  Text(
                                    '${stats[k]}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: lw.stat(k, scheme),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                      ],
                    ),
                  ),
                if (eq != null) ...[
                  const SizedBox(height: 8),
                  items(eq, 'weapon'),
                  const SizedBox(height: 4),
                  items(eq, 'chip'),
                ] else
                  Text(
                    'Équipement non enregistré pour ce combat.',
                    style: theme.textTheme.bodySmall,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Talent total d'un camp (somme des talents connus), null si un talent manque.
/// Gains d'un poireau lus dans le rapport de fin de combat (rangés par le serveur : `xp`, `talentBonus`, `talentGain`), ex.
/// « +1806 XP · bonus de talent 233 % · talent +14 ». Null pour un combat rangé avant ces champs.
String? gainsPoireau(Map x) {
  final xp = x['xp'], bonus = x['talentBonus'], gain = x['talentGain'];
  final parts = [
    if (xp is num) x['xpLocked'] == true ? 'XP bloquée' : '+${xp.toInt()} XP',
    if (bonus is num) 'bonus de talent ${bonus.toInt()} %',
    if (gain is num) 'talent ${gain >= 0 ? '+' : ''}${gain.toInt()}',
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// XP gagnée par notre camp sur le combat, avec le multiplicateur du tournoi s'il y en a un (ex. « +3612 XP (×3) »).
/// Null tant que le combat ne porte pas l'XP.
String? gainsCombat(Map f) {
  final ours = ((f['us'] as List?) ?? [])
      .whereType<Map>()
      .map((x) => x['xp'])
      .whereType<num>();
  if (ours.isEmpty) return null;
  final total = ours.fold<int>(0, (n, xp) => n + xp.toInt());
  final mult = f['xpBonus'];
  return '+$total XP${mult is num && mult > 1 ? ' (×${mult.toInt()})' : ''}';
}

int? talentTotal(List<Map> camp) {
  if (camp.isEmpty || camp.any((x) => x['talent'] is! num)) return null;
  return camp.fold<int>(0, (n, x) => n + (x['talent'] as num).toInt());
}

/// Espérance de victoire (score attendu, formule Elo sur 400 points : victoire 1, nul ½) du camp analysé, selon la règle du
/// serveur (`talentsOf`, `functions/src/fightSet.ts`) : combat fermier, talents des fermiers ; sinon talent moyen de chaque
/// camp. `adversaire` : vue du camp adverse. Null si un talent manque.
double? esperanceVictoire(Map f, {bool adversaire = false}) {
  double? moyenne(Object? camp) {
    final l = ((camp as List?) ?? const []).whereType<Map>().toList();
    if (l.isEmpty || l.any((x) => x['talent'] is! num)) return null;
    return l.fold<double>(0, (n, x) => n + (x['talent'] as num)) / l.length;
  }

  final fermier = f['type'] == 1;
  final nous = fermier
      ? (f['usFarmerTalent'] as num?)?.toDouble()
      : moyenne(f['us']);
  final eux = fermier
      ? (f['themFarmerTalent'] as num?)?.toDouble()
      : moyenne(f['them']);
  if (nous == null || eux == null) return null;
  final (a, b) = adversaire ? (eux, nous) : (nous, eux);
  return 1 / (1 + math.pow(10, (b - a) / 400));
}
