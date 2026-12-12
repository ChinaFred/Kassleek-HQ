import 'package:material_ui/material_ui.dart';

import '../../core/items.dart';
import '../../core/server.dart';
import '../../core/theme.dart';

/// Paliers de conversion capital → gain, repris du front officiel (`src/model/costs.ts`, miroir du serveur
/// Leek Wars) : à partir de `step` points déjà ajoutés, `capital` points donnent `sup` points de caractéristique.
/// Même table côté serveur (`functions/src/capital.ts`, vérification des recommandations) : un changement se fait
/// des deux côtés, avec ses cas dans `test/capital_test.dart` et `functions/test/capital.test.js`.
final _costs = <String, List<(int step, int capital, int sup)>>{
  'life': [(0, 1, 4), (1000, 1, 3), (2000, 1, 2)],
  'strength': [(0, 1, 2), (200, 1, 1), (400, 2, 1), (600, 3, 1)],
  'wisdom': [(0, 1, 2), (200, 1, 1), (400, 2, 1), (600, 3, 1)],
  'agility': [(0, 1, 2), (200, 1, 1), (400, 2, 1), (600, 3, 1)],
  'resistance': [(0, 1, 2), (200, 1, 1), (400, 2, 1), (600, 3, 1)],
  'science': [(0, 1, 2), (200, 1, 1), (400, 2, 1), (600, 3, 1)],
  'magic': [(0, 1, 2), (200, 1, 1), (400, 2, 1), (600, 3, 1)],
  'frequency': [(0, 1, 1)],
  'cores': [for (var i = 0; i <= 8; i++) (i, 20 + 10 * i, 1)],
  'ram': [for (var i = 0; i <= 8; i++) (i, 20 + 10 * i, 1)],
  'tp': [for (var i = 0; i <= 14; i++) (i, 30 + 5 * i, 1)],
  'mp': [for (var i = 0; i <= 8; i++) (i, 20 + 20 * i, 1)],
};

/// Les trois boutons du site : ajouter au moins 1, 10 ou 100 points à la caractéristique.
const _steps = [1, 10, 100];

/// Valeur d'une caractéristique sans capital ni équipement (`baseStatFor` du front officiel).
int _base(String stat, int level) => switch (stat) {
  'life' => 100 + (level - 1) * 3,
  'frequency' => 100,
  'cores' => 1,
  'ram' => 6,
  'tp' => 10,
  'mp' => 3,
  _ => 0,
};

/// Coût en capital et gain pour ajouter au moins `q` points à `stat`, déjà augmentée de `added`
/// (`buttonCost` du front officiel : le palier se lit sur le total déjà ajouté).
(int cost, int gain) capitalPrice(String stat, int added, int q) {
  final steps = _costs[stat]!;
  var cost = 0, gain = 0;
  while (gain < q) {
    var i = 0;
    while (i < steps.length && steps[i].$1 <= added + gain) {
      i++;
    }
    final s = steps[i == 0 ? 0 : i - 1];
    cost += s.$2;
    gain += s.$3;
  }
  return (cost, gain);
}

/// Capital dépensé pour ajouter `added` points à `stat` depuis la création, achat par achat au prix des paliers.
int capitalDepense(String stat, int added) {
  if (!_costs.containsKey(stat) || added <= 0) return 0;
  final (cost, _) = capitalPrice(stat, 0, added);
  return cost;
}

/// Capital investi depuis la création, toutes caractéristiques (`baseStats` : niveau + capital), ou null sans
/// `baseStats`. Vérifié sur l'API réelle : investi + libre = 50 + 5 par niveau gagné.
int? capitalInvesti(Map<String, dynamic> leek) {
  final base = leek['baseStats'];
  if (base is! Map) return null;
  final level = (leek['level'] as num?)?.toInt() ?? 1;
  var total = 0;
  for (final s in _costs.keys) {
    final v = (base[s] as num?)?.toInt();
    if (v != null) total += capitalDepense(s, v - _base(s, level));
  }
  return total;
}

/// Met en attente les gains conseillés `gains` (gain par caractéristique) dans `bonus`/`spent`, au prix des
/// paliers (`capitalPrice`, à partir des points déjà ajoutés `added`) et dans la limite de `capital`. Rend les
/// caractéristiques non préparées : inconnues, gain invalide, capital insuffisant, ou palier qui donne un autre gain.
List<String> preparerCapital(
  Map<String, int> gains,
  int Function(String stat) added,
  int capital,
  Map<String, int> bonus,
  Map<String, int> spent,
) {
  final refus = <String>[];
  var used = spent.values.fold(0, (a, b) => a + b);
  for (final e in gains.entries) {
    final s = e.key;
    if (!_costs.containsKey(s) || e.value <= 0) {
      refus.add(s);
      continue;
    }
    final (cost, gain) = capitalPrice(s, added(s) + (bonus[s] ?? 0), e.value);
    if (gain != e.value || used + cost > capital) {
      refus.add(s);
      continue;
    }
    bonus[s] = (bonus[s] ?? 0) + gain;
    spent[s] = (spent[s] ?? 0) + cost;
    used += cost;
  }
  return refus;
}

/// Caractéristiques en lignes zébrées, avec la dépense du capital comme sur le site : un bouton + par
/// caractéristique ouvre les trois ajouts (1, 10, 100) ; les ajouts restent en attente jusqu'à « Valider ».
class Caracteristiques extends StatefulWidget {
  const Caracteristiques({
    super.key,
    required this.leek,
    required this.columns,
    this.prepare,
  });
  final Map<String, dynamic> leek;
  final int columns;

  /// Gains conseillés par caractéristique, mis en attente à l'ouverture (rien n'est dépensé avant « Valider »).
  final Map<String, int>? prepare;

  @override
  State<Caracteristiques> createState() => _CaracteristiquesState();
}

class _CaracteristiquesState extends State<Caracteristiques> {
  /// Gain en attente et capital correspondant, par caractéristique.
  final _bonus = <String, int>{};
  final _spent = <String, int>{};
  String? _open;
  bool _busy = false;
  String? _error;

  /// Répartition conseillée mise en attente à l'ouverture : texte d'aide près de « Valider ».
  bool _prepare = false;

  Map get _baseStats => (widget.leek['baseStats'] as Map?) ?? const {};
  int get _level => (widget.leek['level'] as num?)?.toInt() ?? 1;
  int get _capital => (widget.leek['capital'] as num?)?.toInt() ?? 0;
  int get _used => _spent.values.fold(0, (a, b) => a + b);
  int get _left => _capital - _used;

  /// Points déjà ajoutés par le capital (stat de base renvoyée par `leek/get` moins la base du niveau).
  int _added(String s) =>
      ((_baseStats[s] as num?)?.toInt() ?? _base(s, _level)) - _base(s, _level);

  @override
  void initState() {
    super.initState();
    final p = widget.prepare;
    if (p == null || p.isEmpty) return;
    if (_capital <= 0 || widget.leek['baseStats'] is! Map) {
      _error = 'Répartition conseillée non préparée : capital libre ou points déjà ajoutés inconnus (lance une synchro).';
      return;
    }
    final refus = preparerCapital(p, _added, _capital, _bonus, _spent);
    _prepare = _bonus.isNotEmpty;
    if (refus.isNotEmpty) {
      _error =
          'Non préparé (capital insuffisant ou caractéristique inconnue) : ${refus.map((s) => statLabels[s] ?? s).join(', ')}.';
    }
  }

  @override
  void didUpdateWidget(Caracteristiques old) {
    super.didUpdateWidget(old);
    // Après une synchro (capital ou caractéristiques changés), les ajouts en attente ne valent plus.
    if (old.leek['capital'] != widget.leek['capital'] ||
        old.leek['baseStats'].toString() !=
            widget.leek['baseStats'].toString()) {
      _bonus.clear();
      _spent.clear();
      _prepare = false;
    }
  }

  void _add(String s, int q) {
    final (cost, gain) = capitalPrice(s, _added(s) + (_bonus[s] ?? 0), q);
    if (cost > _left) return;
    setState(() {
      _bonus[s] = (_bonus[s] ?? 0) + gain;
      _spent[s] = (_spent[s] ?? 0) + cost;
    });
  }

  void _clear(String s) => setState(() {
    _bonus.remove(s);
    _spent.remove(s);
  });

  Future<void> _validate() async {
    final name = widget.leek['name'];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Valider la répartition ?'),
        content: Text(
          '$_used point(s) de capital seront dépensés pour $name. C\'est définitif : seule une '
          'potion de restat de Leek Wars permet de revenir en arrière.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Répartir $_used point${_used > 1 ? 's' : ''}'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    try {
      await callServer('spendCapital', {
        'leekId': widget.leek['id'],
        'bonuses': {
          for (final e in _bonus.entries)
            if (e.value > 0) e.key: e.value,
        },
      });
      if (!mounted) return;
      setState(() {
        _bonus.clear();
        _spent.clear();
        _open = null;
        _prepare = false;
      });
      messenger.showSnackBar(const SnackBar(content: Text('Capital réparti.')));
    } on ServerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    final stats = (widget.leek['stats'] as Map?) ?? const {};
    final canSpend = _capital > 0 && widget.leek['baseStats'] is Map && !_busy;
    final keys = statLabels.keys.toList();
    final columns = widget.columns;
    final rows = <List<String>>[
      for (var i = 0; i < keys.length; i += columns)
        keys.sublist(i, (i + columns).clamp(0, keys.length)),
    ];

    Widget cell(String s) {
      final pending = _bonus[s] ?? 0;
      return Row(
        children: [
          Flexible(
            child: Tooltip(
              message: '${statLabels[s]} : ${statHelp[s]}',
              triggerMode: TooltipTriggerMode.tap,
              showDuration: const Duration(seconds: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  StatIcon(s),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${stats[s] ?? '?'}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: lw.stat(s, scheme),
                            ),
                          ),
                          if (pending > 0)
                            TextSpan(
                              text: ' +$pending',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: lw.greenText,
                              ),
                            ),
                        ],
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_capital > 0)
            IconButton(
              tooltip: 'Augmenter : ${statLabels[s]}',
              iconSize: 18,
              isSelected: _open == s,
              icon: const Icon(Icons.add_box_outlined),
              selectedIcon: const Icon(Icons.indeterminate_check_box_outlined),
              onPressed: canSpend
                  ? () => setState(() => _open = _open == s ? null : s)
                  : null,
            ),
        ],
      );
    }

    Widget panel(String s) {
      final added = _added(s) + (_bonus[s] ?? 0);
      return Container(
        width: double.infinity,
        color: scheme.surfaceContainerHigh,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            StatIcon(s, size: 18),
            Text(
              statLabels[s]!,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            for (final q in _steps)
              Builder(
                builder: (_) {
                  final (cost, gain) = capitalPrice(s, added, q);
                  return Tooltip(
                    message: '$cost capital ⇔ $gain ${statLabels[s]}',
                    child: OutlinedButton(
                      onPressed: cost > _left ? null : () => _add(s, q),
                      child: Text('+$gain ($cost)'),
                    ),
                  );
                },
              ),
            if ((_bonus[s] ?? 0) > 0)
              TextButton.icon(
                onPressed: () => _clear(s),
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('Remettre à zéro'),
              ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(border: Border.all(color: scheme.outline)),
          child: Column(
            children: [
              for (var r = 0; r < rows.length; r++) ...[
                Container(
                  color: r.isOdd ? lw.row : scheme.surface,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Row(
                    children: [
                      for (var c = 0; c < columns; c++)
                        Expanded(
                          child: c >= rows[r].length
                              ? const SizedBox.shrink()
                              : cell(rows[r][c]),
                        ),
                    ],
                  ),
                ),
                if (_open != null && rows[r].contains(_open)) panel(_open!),
              ],
            ],
          ),
        ),
        if (capitalInvesti(widget.leek) case final investi?)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Capital investi depuis la création : $investi'
              '${_capital > 0 ? ' · $_capital à répartir' : ''}',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
        if (_capital > 0 && widget.leek['baseStats'] is! Map)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Lance une synchro pour répartir le capital : les coûts dépendent des points déjà ajoutés.',
              style: TextStyle(color: scheme.error),
            ),
          ),
        if (_used > 0 || _busy)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (_prepare)
                  Text(
                    'Répartition conseillée préparée : vérifie, puis valide.',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                Text(
                  'Capital restant : $_left / $_capital',
                  style: TextStyle(fontWeight: FontWeight.bold, color: lw.gold),
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _bonus.clear();
                          _spent.clear();
                          _prepare = false;
                        }),
                  child: const Text('Tout annuler'),
                ),
                FilledButton(
                  onPressed: _busy ? null : _validate,
                  child: Text(_busy ? 'Envoi…' : 'Valider ($_used)'),
                ),
              ],
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_error!, style: TextStyle(color: scheme.error)),
          ),
      ],
    );
  }
}

/// Capital que coûte un build sans composants (caractéristiques au-dessus de la base de son niveau) : repère
/// d'équité entre les builds d'un tournoi (même calcul que `buildCapital`, `functions/src/tournament.ts`).
int capitalBuild(Map build) {
  final level = (build['level'] as num?)?.toInt() ?? 1;
  var total = 0;
  for (final s in _costs.keys) {
    final base = _base(s, level);
    total += capitalDepense(s, ((build[s] as num?)?.toInt() ?? base) - base);
  }
  return total;
}
