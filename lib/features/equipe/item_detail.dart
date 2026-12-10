import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/items.dart';
import '../../core/theme.dart';
import 'achat.dart';
import 'equiper.dart';

/// Libellé d'un type d'effet (texte du front officiel, `src/lang/fr/effect.json`). `{0}`/`{1}` : bornes.
const _labels = <int, String>{
  1: 'Dégâts',
  2: 'Soin',
  3: 'Force',
  4: 'Agilité',
  5: 'Bouclier relatif (%)',
  6: 'Bouclier absolu',
  7: 'PM',
  8: 'PT',
  9: 'Diminue tous les effets (%)',
  10: 'Téléporte le lanceur',
  11: 'Échange deux entités de place',
  12: 'Vie maximum et soin',
  13: 'Poison',
  14: 'Invocation',
  15: 'Résurrection',
  16: 'Tue les cibles',
  17: 'Retire des PM',
  18: 'Retire des PT',
  19: 'Retire de la force',
  20: 'Renvoi de dégâts (%)',
  21: 'Résistance',
  22: 'Sagesse',
  23: 'Retire tous les poisons',
  24: 'Retire de la magie',
  25: 'Séquelles',
  26: 'Vulnérabilité (%)',
  27: 'Vulnérabilité absolue',
  28: 'Dégâts (% de la vie du lanceur)',
  29: 'Vole les boucliers absolus',
  30: 'Dégâts nova',
  31: 'PM (fixe)',
  32: 'PT (fixe)',
  33: 'Poison reçu converti en science (%)',
  34: 'Dégâts reçus convertis en bouclier absolu (%)',
  35: 'Dégâts reçus convertis en force (%)',
  36: 'Dégâts nova reçus convertis en magie (%)',
  37: 'Bouclier absolu (fixe)',
  38: 'Force (fixe)',
  39: 'Magie (fixe)',
  40: 'Science (fixe)',
  41: 'Agilité (fixe)',
  42: 'Résistance (fixe)',
  43: 'Propagation (cases)',
  44: 'Sagesse (fixe)',
  45: 'Vie maximum',
  46: 'Attire vers la cellule cible',
  47: 'Retire de l\'agilité',
  48: 'Retire de la sagesse',
  49: 'Retire toutes les entraves',
  50: 'PM par déplacement subi',
  51: 'Repousse vers la cellule cible',
  52: 'Puissance',
  53: 'Repousse (cases)',
  54: 'Bouclier relatif (fixe, %)',
  55: 'Agilité par allié mort',
  56: 'PT par entité tuée',
  57: 'Soin (fixe)',
  58: 'Soin par coup critique',
  59: 'Ajoute un état',
  60: 'Retire tous les effets',
  61: 'Soigne du total de l\'effet précédent',
  63: 'Dégâts reçus convertis en résistance (%)',
  64: 'Fait détoner les poisons (%)',
};

/// Caractéristique qui multiplie chaque type d'effet : valeur × (1 + carac / 100), comme le front officiel
/// (`src/component/market/effect.vue`). Les types absents ne dépendent d'aucune caractéristique.
/// Même table côté serveur (`functions/src/gameRules.ts`, valeurs envoyées aux recommandations) : un changement se
/// fait des deux côtés.
const _scaling = <int, String>{
  1: 'strength',
  2: 'wisdom',
  12: 'wisdom',
  5: 'resistance',
  6: 'resistance',
  20: 'agility',
  3: 'science',
  4: 'science',
  7: 'science',
  8: 'science',
  21: 'science',
  22: 'science',
  25: 'science',
  30: 'science',
  45: 'science',
  13: 'magic',
  17: 'magic',
  18: 'magic',
  19: 'magic',
  24: 'magic',
  47: 'magic',
  48: 'magic',
  28: 'life',
};

/// Facteur d'un coup critique (`Effect.CRITICAL_FACTOR` du moteur leek-wars-generator). Chance : agilité / 1000
/// (`Fight.generateCritical`). Le facteur s'applique à la valeur de l'effet, brute ou multipliée par la carac.
const _critical = 1.3;

/// Effets bruts (« fixes ») : valeur appliquée telle quelle, sans caractéristique (`EffectRaw*` du moteur).
const _raw = {31, 32, 37, 38, 39, 40, 41, 42, 44, 52, 54, 57};

/// Cibles d'un effet (`targets` du catalogue, masque du moteur : 1 ennemis, 2 alliés, 4 lanceur, 8 poireaux,
/// 16 bulbes), en clair ; null si le masque est vide.
String? _cibles(int t) {
  if (t == 0) return null;
  if (t == 31) return 'tout le monde';
  // Poireaux (8) et bulbes (16) restreignent les alliés et les ennemis, pas le lanceur.
  final poireaux = t & 8 != 0, bulbes = t & 16 != 0;
  final qui = [
    if (t & 4 != 0) 'toi',
    if (t & 2 != 0)
      poireaux && !bulbes
          ? 'tes poireaux alliés'
          : bulbes && !poireaux
          ? 'tes bulbes'
          : 'tes alliés',
    if (t & 1 != 0)
      poireaux && !bulbes
          ? 'les poireaux ennemis'
          : bulbes && !poireaux
          ? 'les bulbes ennemis'
          : 'les ennemis',
  ];
  if (qui.isEmpty) return null;
  return qui.length == 1
      ? qui.first
      : '${qui.sublist(0, qui.length - 1).join(', ')} et ${qui.last}';
}

/// Ouvre la fiche d'un objet : coût, portée, effets, et valeur de chaque effet selon les caractéristiques
/// du poireau, modifiables pour simuler. `onRemove` : objet équipé sur ce poireau, bouton « Retirer ».
/// `leekId` : bouton « Équiper » sur ce poireau (à la place du modèle `replaces` s'il est donné), dès que l'objet
/// est dans l'inventaire, par exemple juste après l'achat.
Future<void> showItemDetail(
  BuildContext context, {
  required String kind,
  required int template,
  required Map stats,
  int? farmerId,
  int? leekId,
  int? replaces,
  VoidCallback? onRemove,
  VoidCallback? onReplace,
}) => showDialog(
  context: context,
  builder: (_) => _ItemDetail(
    kind: kind,
    template: template,
    stats: stats,
    farmerId: farmerId,
    leekId: leekId,
    replaces: replaces,
    onRemove: onRemove,
    onReplace: onReplace,
  ),
);

class _ItemDetail extends StatefulWidget {
  const _ItemDetail({
    required this.kind,
    required this.template,
    required this.stats,
    this.farmerId,
    this.leekId,
    this.replaces,
    this.onRemove,
    this.onReplace,
  });
  final String kind;
  final int template;
  final Map stats;

  /// Retire l'objet du poireau (fiche ouverte depuis une case équipée) ; null : pas de bouton.
  final VoidCallback? onRemove;

  /// Objet équipé : « Remplacer… » ouvre le choix d'un autre objet, puis fait l'échange.
  final VoidCallback? onReplace;

  /// Compte qui achèterait l'objet (bouton « Acheter », J10) ; null : pas d'achat proposé.
  final int? farmerId;

  /// Poireau à équiper (bouton « Équiper ») et modèle qu'il remplace ; null : pas de bouton.
  final int? leekId;
  final int? replaces;

  @override
  State<_ItemDetail> createState() => _ItemDetailState();
}

class _ItemDetailState extends State<_ItemDetail> {
  final _fields = <String, TextEditingController>{};

  int _real(String s) => (widget.stats[s] as num?)?.toInt() ?? 0;
  int _sim(String s) => int.tryParse(_fields[s]?.text ?? '') ?? _real(s);

  TextEditingController _field(String s) =>
      _fields.putIfAbsent(s, () => TextEditingController(text: '${_real(s)}'));

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: catalog,
    builder: (context, cat, _) {
      final item = cat['${widget.kind}_${widget.template}'] as Map?;
      final name = item?['name'] as String? ?? '#${widget.template}';
      final effects = ((item?['effects'] as List?) ?? const []).cast<Map>();
      final passive = ((item?['passiveEffects'] as List?) ?? const [])
          .cast<Map>();
      final used = {
        for (final e in [...effects, ...passive])
          if (_scaling[e['id']] != null) _scaling[e['id']]!,
        if ([
          ...effects,
          ...passive,
        ].any((e) => _scaling[e['id']] != null || _raw.contains(e['id'])))
          'agility',
        if (effects.any((e) => e['id'] == 1)) 'wisdom',
      }.toList();
      final theme = Theme.of(context);
      // Téléphone : actions secondaires en icônes, fermeture par la croix du titre.
      final petit = MediaQuery.sizeOf(context).width < largeurDeuxColonnes;
      void retirer() {
        Navigator.pop(context);
        widget.onRemove!();
      }

      void remplacer() {
        Navigator.pop(context);
        widget.onReplace!();
      }

      final acheter = widget.farmerId == null
          ? null
          : AcheterBouton(
              farmerId: widget.farmerId!,
              kind: widget.kind,
              itemId: widget.template,
            );
      final equiper = widget.leekId == null
          ? null
          : EquiperBouton(
              leekId: widget.leekId!,
              kind: widget.kind,
              itemId: widget.template,
              replaces: widget.replaces,
            );
      return AlertDialog(
        title: Row(
          children: [
            ItemImage(kind: widget.kind, name: name, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(itemLabel(item, widget.template)),
                  SelectableText(
                    itemConstant(widget.kind, name),
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(fontFamily: 'monospace'),
                  ),
                ],
              ),
            ),
            if (petit)
              IconButton(
                tooltip: 'Fermer',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
          ],
        ),
        content: SizedBox(
          width: 520,
          child: item == null || item['effects'] == null
              ? const Text(
                  'Effets inconnus : lance une synchro pour mettre à jour le catalogue.',
                )
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        [
                          'Niveau ${item['level']}',
                          if (item['cost'] != null) '${item['cost']} PT',
                          if (item['minRange'] != null)
                            'portée ${item['minRange']}–${item['maxRange']}',
                          if (item['cooldown'] != null && item['cooldown'] != 0)
                            'recharge ${item['cooldown']} tour(s)',
                          if (item['maxUses'] != null && item['maxUses'] != -1)
                            '${item['maxUses']} utilisation(s) par tour',
                        ].join(' · '),
                        style: theme.textTheme.bodySmall,
                      ),
                      if (used.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Simulation : modifie une caractéristique pour voir l\'effet.',
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [for (final s in used) _statField(s)],
                        ),
                        if (_fields.values.any(
                          (c) => c.text != '${_real(_key(c))}',
                        ))
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              icon: const Icon(Icons.undo, size: 18),
                              label: const Text('Valeurs du poireau'),
                              onPressed: () => setState(() {
                                for (final e in _fields.entries) {
                                  e.value.text = '${_real(e.key)}';
                                }
                              }),
                            ),
                          ),
                      ],
                      const SizedBox(height: 12),
                      Text('Effets', style: theme.textTheme.titleSmall),
                      if (used.contains('agility')) _critique(),
                      for (final e in effects) ..._effectLines(e),
                      if (passive.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Effets passifs',
                          style: theme.textTheme.titleSmall,
                        ),
                        for (final e in passive) ..._effectLines(e),
                      ],
                    ],
                  ),
                ),
        ),
        actions: petit
            ? [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.onRemove != null || widget.onReplace != null)
                      Row(
                        children: [
                          if (widget.onRemove != null)
                            IconButton(
                              tooltip: 'Retirer du poireau',
                              icon: const Icon(Icons.remove_circle_outline),
                              color: theme.colorScheme.error,
                              onPressed: retirer,
                            ),
                          if (widget.onRemove != null &&
                              widget.onReplace != null)
                            const SizedBox(width: 8),
                          if (widget.onReplace != null)
                            IconButton(
                              tooltip: 'Remplacer par un autre objet',
                              icon: const Icon(Icons.swap_horiz),
                              onPressed: remplacer,
                            ),
                        ],
                      ),
                    if (equiper != null)
                      Align(alignment: Alignment.centerRight, child: equiper),
                    if (acheter != null)
                      Align(alignment: Alignment.centerRight, child: acheter),
                  ],
                ),
              ]
            : [
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (widget.onRemove != null)
                      TextButton(
                        onPressed: retirer,
                        style: TextButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                        child: const Text('Retirer'),
                      ),
                    if (widget.onReplace != null)
                      TextButton(
                        onPressed: remplacer,
                        child: const Text('Remplacer…'),
                      ),
                    ?equiper,
                    ?acheter,
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Fermer'),
                    ),
                  ],
                ),
              ],
      );
    },
  );

  String _key(TextEditingController c) =>
      _fields.entries.firstWhere((e) => e.value == c).key;

  Widget _statField(String s) => SizedBox(
    width: 120,
    child: TextField(
      controller: _field(s),
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(
        isDense: true,
        prefixIcon: Padding(
          padding: const EdgeInsets.all(8),
          child: StatIcon(s, size: 18),
        ),
        prefixIconConstraints: const BoxConstraints(),
        labelText: statLabels[s],
        helperText: _sim(s) == _real(s) ? 'poireau' : 'réel : ${_real(s)}',
      ),
      onChanged: (_) => setState(() {}),
    ),
  );

  /// Une ligne par effet, puis une ligne par caractéristique qui le modifie.
  /// Chances de coup critique, une fois pour tous les effets ; chaque effet affiche ensuite sa valeur critique.
  Widget _critique() {
    final a = _sim('agility');
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    final pct = a % 10 == 0 ? '${a ~/ 10}' : (a / 10).toStringAsFixed(1);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          StatIcon('agility', size: 16),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Coup critique : $pct % de chances (agilité $a), tous les effets ×$_critical',
              style: TextStyle(color: lw.stat('agility', scheme)),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _effectLines(Map e) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    final id = e['id'] as int?;
    final v1 = (e['value1'] as num?) ?? 0;
    final v2 = (e['value2'] as num?) ?? 0;
    final turns = (e['turns'] as num?)?.toInt() ?? 0;
    final caster = ((e['modifiers'] as num?)?.toInt() ?? 0) & 4 != 0;
    String fmt(num n) =>
        n == n.roundToDouble() ? '${n.round()}' : n.toStringAsFixed(1);
    String range(num a, num b) =>
        fmt(a) == fmt(b) ? fmt(a) : '${fmt(a)} à ${fmt(b)}';
    final head = [
      _labels[id] ?? 'Effet n°$id',
      if (id != 14 && id != 59 && (v1 != 0 || v2 != 0)) range(v1, v1 + v2),
      if (turns == -1)
        'à l\'infini'
      else if (turns > 0)
        'pendant $turns tour(s)',
      if (caster)
        'sur le lanceur'
      else if (_cibles((e['targets'] as num?)?.toInt() ?? 0) case final c?)
        'sur $c',
    ].join(' · ');
    Widget sub(String stat, String text) => Padding(
      padding: const EdgeInsets.only(left: 20, top: 2),
      child: Row(
        children: [
          StatIcon(stat, size: 16),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text, style: TextStyle(color: lw.stat(stat, scheme))),
          ),
        ],
      ),
    );
    final stat = _scaling[id];
    final mods = (e['modifiers'] as num?)?.toInt() ?? 0;
    final lines = <Widget>[
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(head, style: const TextStyle(fontWeight: FontWeight.bold)),
      ),
      if (mods & ~4 != 0)
        Padding(
          padding: const EdgeInsets.only(left: 20, top: 2),
          child: Text(
            [
              if (mods & 1 != 0) 'cumulable',
              if (mods & 2 != 0) 'multiplié par le nombre de cibles',
              if (mods & 8 != 0) 'non remplaçable',
              if (mods & 16 != 0) 'irréductible',
            ].join(' · '),
            style: const TextStyle(fontStyle: FontStyle.italic),
          ),
        ),
    ];
    // Valeur avant critique : carac du lanceur (force, sagesse…), ou valeur brute pour un effet « fixe ».
    num lo = v1, hi = v1 + v2;
    if (stat != null) {
      final c = _sim(stat);
      final boost = stat == 'life' ? c / 100 : 1 + c / 100;
      lo = v1 * boost;
      hi = (v1 + v2) * boost;
      lines.add(
        sub(
          stat,
          stat == 'life'
              ? '${statLabels[stat]} $c → dégâts ${range(lo, hi)}'
              : '${statLabels[stat]} $c → ×${fmt(boost)} → ${range(lo, hi)}',
        ),
      );
    } else if (_raw.contains(id)) {
      lines.add(
        Padding(
          padding: const EdgeInsets.only(left: 20, top: 2),
          child: Text(
            'Effet brut : aucune caractéristique ne le modifie.',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    if (stat != null || _raw.contains(id)) {
      lines.add(
        sub(
          'agility',
          'En coup critique : ${range(lo * _critical, hi * _critical)}',
        ),
      );
    }
    if (id == 1) {
      final w = _sim('wisdom');
      lines.add(
        sub(
          'wisdom',
          'Vol de vie (vient de la sagesse du poireau, pas de l\'objet) : sagesse $w → soin ${range(lo * w / 1000, hi * w / 1000)} (dégâts infligés après boucliers × sagesse / 1000)',
        ),
      );
    }
    return lines;
  }
}
