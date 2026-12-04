import 'package:material_ui/material_ui.dart';

import '../../core/items.dart';
import '../../core/server.dart';
import '../../core/theme.dart';

/// Paliers de conversion capital → gain de caractéristique, repris du front officiel (`src/model/costs.ts`,
/// miroir des constantes du serveur Leek Wars) : à partir de `step` points déjà investis, `capital` points
/// donnent `sup` points de caractéristique.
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

/// Valeur d'une caractéristique sans capital ni équipement, au niveau donné.
int _base(String stat, int level) => switch (stat) {
  'life' => 100 + (level - 1) * 3,
  'frequency' => 100,
  'cores' => 1,
  'ram' => 6,
  'tp' => 10,
  'mp' => 3,
  _ => 0,
};

/// Coût en capital et gain obtenus en ajoutant `q` points à `stat`, déjà investie de `invested`.
(int cost, int gain) _price(String stat, int invested, int q) {
  final steps = _costs[stat]!;
  var cost = 0, gain = 0;
  while (gain < q) {
    var i = 0;
    while (i < steps.length && steps[i].$1 <= invested + gain) {
      i++;
    }
    final s = steps[i == 0 ? 0 : i - 1];
    cost += s.$2;
    gain += s.$3;
  }
  return (cost, gain);
}

/// Capital rendu en retirant un ajout `added` posé sur `invested` (même calcul, à l'envers).
int _refund(String stat, int invested, int added) =>
    added == 0 ? 0 : _price(stat, invested, added).$1;

Future<void> showCapitalDialog(
  BuildContext context,
  Map<String, dynamic> leek,
) => showDialog(context: context, builder: (_) => _CapitalDialog(leek));

class _CapitalDialog extends StatefulWidget {
  const _CapitalDialog(this.leek);
  final Map<String, dynamic> leek;

  @override
  State<_CapitalDialog> createState() => _CapitalDialogState();
}

class _CapitalDialogState extends State<_CapitalDialog> {
  final _bonus = {for (final s in _costs.keys) s: 0};
  final _busy = ValueNotifier(false);
  String? _error;

  int get _level => widget.leek['level'] as int;
  int get _total => (widget.leek['capital'] as int?) ?? 0;
  Map get _baseStats => (widget.leek['baseStats'] as Map?) ?? const {};
  int _invested(String s) =>
      ((_baseStats[s] as num?)?.toInt() ?? _base(s, _level)) - _base(s, _level);
  int get _used => _bonus.entries.fold(
    0,
    (sum, e) => sum + _refund(e.key, _invested(e.key), e.value),
  );
  int get _left => _total - _used;

  Future<void> _validate() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Valider la répartition ?'),
        content: Text(
          '$_used points de capital seront dépensés pour ${widget.leek['name']}. '
          'C\'est définitif : seule une potion de restat de Leek Wars permet de revenir en arrière.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Valider'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _busy.value = true;
    try {
      await callServer('spendCapital', {
        'leekId': widget.leek['id'],
        'bonuses': {
          for (final e in _bonus.entries)
            if (e.value > 0) e.key: e.value,
        },
      });
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(
          const SnackBar(content: Text('Capital réparti.')),
        );
      }
    } on ServerException catch (e) {
      setState(() => _error = e.message);
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    final hasBase = widget.leek['baseStats'] is Map;
    return AlertDialog(
      title: Text('Capital de ${widget.leek['name']}'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$_left / $_total points de capital libres',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: _left == 0 ? scheme.error : lw.gold,
                ),
              ),
              if (!hasBase)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Lance une synchro avant de répartir : les coûts dépendent du capital déjà investi.',
                    style: TextStyle(color: scheme.error),
                  ),
                ),
              const SizedBox(height: 8),
              for (final s in _costs.keys)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      StatIcon(s),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text:
                                    '${(_baseStats[s] as num?) ?? _base(s, _level)}',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: lw.stat(s, scheme),
                                ),
                              ),
                              if (_bonus[s]! > 0)
                                TextSpan(
                                  text: ' +${_bonus[s]}',
                                  style: TextStyle(color: lw.greenText),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (_bonus[s]! > 0)
                        IconButton(
                          tooltip: 'Annuler l\'ajout',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.undo, size: 18),
                          onPressed: () => setState(() => _bonus[s] = 0),
                        ),
                      for (final q
                          in s == 'life' || _costs[s]!.length == 4
                              ? [1, 10, 100]
                              : [1])
                        Builder(
                          builder: (_) {
                            final (cost, gain) = _price(
                              s,
                              _invested(s) + _bonus[s]!,
                              q,
                            );
                            return Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: Tooltip(
                                message:
                                    '$cost capital ⇔ +$gain ${statLabels[s]}',
                                child: OutlinedButton(
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(44, 32),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                    ),
                                  ),
                                  onPressed: !hasBase || cost > _left
                                      ? null
                                      : () => setState(
                                          () => _bonus[s] = _bonus[s]! + gain,
                                        ),
                                  child: Text('+$gain'),
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error!, style: TextStyle(color: scheme.error)),
                ),
            ],
          ),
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
            onPressed: busy || _used == 0 ? null : _validate,
            child: Text(busy ? 'Envoi…' : 'Valider ($_used)'),
          ),
        ),
      ],
    );
  }
}
