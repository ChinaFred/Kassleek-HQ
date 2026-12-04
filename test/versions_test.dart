import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/versions_page.dart';

Map t(int n, num obs, num exp, num margin) => {
  'n': n,
  'observed': obs,
  'expected': exp,
  'gap': obs - exp,
  'margin': margin,
};

void main() {
  test('verdict d\'une série : trop peu, dans la marge, mieux que prévu', () {
    expect(
      verdictSerie(t(12, 8, 6, 3.4)),
      '8 victoires sur 12 combats, on en attendait 6. Pas encore assez de combats pour juger (il en faut 20).',
    );
    expect(
      verdictSerie(t(40, 22.5, 20, 6.2)),
      contains('l\'écart (+2,5) reste dans ce que le hasard peut faire (±6,2)'),
    );
    expect(verdictSerie(t(40, 30, 20, 6.2)), contains('mieux que prévu'));
  });

  test('comparaison avec la version précédente', () {
    Map v(int n, Map? c) => {
      'all': t(n, 0, 0, 0),
      'vsPrevious': c,
      'number': 2,
    };
    final prev = {'all': t(30, 0, 0, 0), 'number': 1};
    expect(
      verdictComparaison(v(30, {'per10': 1.5, 'margin10': 2.4}), prev),
      'Par rapport à la version 1 : 1,5 victoire de plus pour 10 combats, à talent d\'adversaire égal. '
      'La différence reste dans la marge du hasard (±2,4) : on ne peut pas encore conclure.',
    );
    expect(
      verdictComparaison(v(30, {'per10': -3, 'margin10': 2.4}), prev),
      endsWith(
        '3 victoires de moins pour 10 combats, à talent d\'adversaire égal. La différence est nette.',
      ),
    );
    expect(verdictComparaison(v(30, null), prev), isNull);
  });
}
