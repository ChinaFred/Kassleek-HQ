import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/indicateurs.dart';

Map side(int n, Map<String, num> medians) => {
  'n': n,
  'metrics': {
    for (final e in medians.entries)
      e.key: {'median': e.value, 'mean': e.value, 'n': n},
  },
};

void main() {
  test('constats : faits chiffrés, défaites serrées, échantillon fragile', () {
    final c = constats({
      'total': 50,
      'win': 30,
      'draw': 2,
      'loss': 18,
      'noDetail': 3,
      'turnLimit': 0,
      'wins': side(28, {'dmgOut': 900, 'tpAvg': 12}),
      'draws': side(2, {'dmgOut': 750, 'tpAvg': 11}),
      'losses': side(17, {
        'enemyLifePct': 15,
        'deathTurn': 9,
        'dmgOut': 600,
        'tpAvg': 11.5,
        'tpUnderPct': 40,
      }),
    });
    expect(
      c.first,
      '60 % de victoires sur 50 combats (30 victoires, 2 nuls, 18 défaites).',
    );
    expect(c.any((s) => s.startsWith('3 combats sans détail')), isTrue);
    expect(
      c.any(
        (s) =>
            s.contains(
              '15 % de ses PV en général (sur 17 combats seulement, à prendre avec prudence)',
            ) &&
            s.contains('de peu'),
      ),
      isTrue,
    );
    expect(
      c,
      contains(
        'Dégâts infligés : 900 dans une victoire, 750 dans un nul, 600 dans une défaite, en général.',
      ),
    );
    expect(
      c,
      contains(
        'PT dépensés par tour : 12 dans une victoire, 11 dans un nul, 11,5 dans une défaite, en général.',
      ),
    );
    expect(c.any((s) => s.contains('40 % de ses tours')), isTrue);
  });

  test('constats : aucun combat avec détail ne donne que le bilan', () {
    final c = constats({
      'total': 4,
      'win': 1,
      'loss': 3,
      'noDetail': 4,
      'wins': {'n': 0},
      'losses': {'n': 0},
    });
    expect(c.length, 2);
  });
}
