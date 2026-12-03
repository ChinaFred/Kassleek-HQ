import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/stats/stats.dart';

void main() {
  test('score attendu : talents égaux = 0,5 ; +400 de talent ≈ 0,91', () {
    expect(expectedScore(500, 500), closeTo(0.5, 1e-9));
    expect(expectedScore(900, 500), closeTo(0.909, 1e-3));
  });

  test(
    'écart pondéré : battre un plus fort compte plus que battre un plus faible',
    () {
      Map<String, dynamic> f(String r, num us, num them, String k) => {
        'result': r,
        'k': k,
        'us': [
          {'talent': us},
        ],
        'them': [
          {'talent': them},
        ],
      };
      final g = groupBy([
        f('win', 500, 900, 'A'),
        f('win', 900, 500, 'B'),
        f('draw', 500, 500, 'B'),
      ], (x) => x['k']);
      expect(
        g['A']!.delta,
        closeTo(1 - expectedScore(500, 900), 1e-9),
      ); // ≈ +0,91
      expect(g['B']!.n, 2);
      expect(g['B']!.winRate, 0.5);
      expect(
        g['B']!.delta,
        closeTo(((1 + 0.5) - (expectedScore(900, 500) + 0.5)) / 2, 1e-9),
      );
      expect(g['A']!.fragile, isTrue);
    },
  );

  test(
    'clé liste : un combat compte dans chaque groupe ; clé nulle : exclu',
    () {
      final g = groupBy([
        {
          'result': 'win',
          'items': [1, 2],
          'us': [],
          'them': [],
        },
        {'result': 'loss', 'items': null, 'us': [], 'them': []},
      ], (x) => x['items']);
      expect(g.keys, unorderedEquals(['1', '2']));
      expect(g['1']!.delta, isNull); // talents inconnus : pas d'écart pondéré
    },
  );
}
