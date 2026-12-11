import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/fight_tile.dart';

// Espérance de victoire : même règle que `expectedScore`/`talentsOf` du serveur (functions/src/fightSet.ts).
void main() {
  test('solo : talents égaux 50 %, 400 points d\'écart 1/11', () {
    Map f(int nous, int eux) => {
      'type': 0,
      'us': [
        {'talent': nous},
      ],
      'them': [
        {'talent': eux},
      ],
    };
    expect(esperanceVictoire(f(700, 700)), closeTo(0.5, 1e-9));
    expect(esperanceVictoire(f(300, 700)), closeTo(1 / 11, 1e-9));
    expect(
      esperanceVictoire(f(300, 700), adversaire: true),
      closeTo(10 / 11, 1e-9),
    );
  });

  test('équipe : talent moyen ; fermier : talents des fermiers ; talent manquant : null', () {
    expect(
      esperanceVictoire({
        'type': 2,
        'us': [
          {'talent': 600},
          {'talent': 800},
        ],
        'them': [
          {'talent': 700},
        ],
      }),
      closeTo(0.5, 1e-9),
    );
    expect(
      esperanceVictoire({
        'type': 1,
        'usFarmerTalent': 1000,
        'themFarmerTalent': 600,
        'us': [],
        'them': [],
      }),
      closeTo(10 / 11, 1e-9),
    );
    expect(
      esperanceVictoire({
        'type': 0,
        'us': [
          {'talent': 1},
        ],
        'them': [
          {'name': 'x'},
        ],
      }),
      isNull,
    );
  });
}
