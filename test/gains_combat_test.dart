import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/fight_tile.dart';

void main() {
  test('gains du combat : somme de notre camp, multiplicateur du tournoi, null sans XP', () {
    expect(
      gainsCombat({
        'us': [
          {'xp': 1806},
          {'xp': 900},
        ],
        'xpBonus': 1,
      }),
      '+2706 XP',
    );
    expect(
      gainsCombat({
        'us': [
          {'xp': 4246},
        ],
        'xpBonus': 3,
      }),
      '+4246 XP (×3)',
    );
    expect(
      gainsCombat({
        'us': [
          {'name': 'A'},
        ],
      }),
      isNull,
    );
    expect(
      gainsCombat({
        'us': [
          {'xp': null},
        ],
        'xpBonus': null,
      }),
      isNull,
    );
  });
  test('gains d\'un poireau : XP, bonus de talent, talent ; XP bloquée', () {
    expect(
      gainsPoireau({'xp': 1806, 'talentBonus': 233, 'talentGain': 14}),
      '+1806 XP · bonus de talent 233 % · talent +14',
    );
    expect(
      gainsPoireau({'xp': 0, 'xpLocked': true, 'talentGain': -7}),
      'XP bloquée · talent -7',
    );
    expect(gainsPoireau({'name': 'A'}), isNull);
  });
}
