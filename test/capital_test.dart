import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/equipe/caracteristiques.dart';

// Valeurs attendues calculées avec la table `src/model/costs.ts` du front officiel.
void main() {
  test('force : +2 par point de capital sous 200', () {
    expect(capitalPrice('strength', 0, 1), (1, 2));
    expect(capitalPrice('strength', 0, 10), (5, 10));
    expect(capitalPrice('strength', 0, 100), (50, 100));
  });

  test('force : le palier change en cours d\'ajout', () {
    // 195 → 201 par +2 (3 capital), puis +1 par capital jusqu'à 10 de gain.
    expect(capitalPrice('strength', 195, 10), (7, 10));
    // Au-delà de 400 : 2 capital par point.
    expect(capitalPrice('strength', 400, 1), (2, 1));
  });

  test('PT : coût croissant de 30 à 75 pour 10 points', () {
    expect(capitalPrice('tp', 0, 1), (30, 1));
    expect(capitalPrice('tp', 0, 10), (525, 10));
  });

  test('vie : +4 par capital sous 1000', () {
    expect(capitalPrice('life', 834, 10), (3, 12));
  });

  test('capital investi : Kassbi niveau 98 (API réelle, 530 + 5 libres = 50 + 5 × 97)', () {
    expect(
      capitalInvesti({
        'level': 98,
        'baseStats': {
          'life': 991,
          'frequency': 110,
          'cores': 3,
          'ram': 6,
          'tp': 10,
          'mp': 6,
          'strength': 270,
          'wisdom': 40,
          'agility': 10,
          'resistance': 10,
          'science': 0,
          'magic': 0,
        },
      }),
      530,
    );
    expect(capitalInvesti({'level': 3}), isNull);
  });
}
