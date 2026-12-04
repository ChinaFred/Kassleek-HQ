import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/analyse_combat_page.dart';

void main() {
  test(
    'lecture d\'une défaite serrée : PT perdus, coupures, interruption, erreur',
    () {
      final ind = {
        'turns': 3,
        'enemyLifePct': 12,
        'leeks': [
          {
            'name': 'Kassbi',
            'dmgOut': 1240,
            'dmgIn': 900,
            'healIn': 0,
            'deathTurn': 3,
          },
        ],
      };
      final report = {
        'entities': [
          {
            'name': 'Kassbi',
            'summonOf': null,
            'turns': [
              {
                'turn': 1,
                'tpUsed': 10,
                'tpMax': 10,
                'mpUsed': 3,
                'mpMax': 3,
                'dealt': 0,
                'taken': 0,
              },
              {
                'turn': 2,
                'tpUsed': 6,
                'tpMax': 10,
                'mpUsed': 3,
                'mpMax': 3,
                'dealt': 800,
                'taken': 400,
              },
              {
                'turn': 3,
                'tpUsed': 7,
                'tpMax': 10,
                'mpUsed': 0,
                'mpMax': 3,
                'dealt': 0,
                'taken': 500,
              },
            ],
          },
          {
            'name': 'Bulbe rocheux',
            'summonOf': 'Kassbi',
            'turns': [
              {
                'turn': 2,
                'tpUsed': 2,
                'tpMax': 2,
                'mpUsed': 0,
                'mpMax': 0,
                'dealt': 40,
                'taken': 0,
              },
            ],
          },
        ],
        'cuts': [
          {
            'turns': [1, 2],
            'who': 'Kassbi',
            'text': 'COUPURE',
            'count': 2,
          },
        ],
        'interruptions': [
          {
            'turns': [3],
            'who': 'Kassbi',
            'text': 'x',
            'count': 1,
          },
        ],
        'errors': [
          {
            'turns': [2],
            'who': 'Kassbi',
            'text': 'Valeur invalide',
            'count': 2,
          },
        ],
        'warnings': [],
      };
      final l = lireCombat({'result': 'loss'}, ind, report);
      expect(l.resume, [
        'Défaite en 3 tours : il restait 12 % de vie à l\'adversaire le plus touché.',
        'Kassbi a infligé 1 240 dégâts et en a reçu 900.',
        'Kassbi est mort au tour 3.',
      ]);
      expect(l.bien, [
        'Meilleur tour : le tour 2, avec 800 dégâts infligés.',
        'Tous les PT dépensés à 1 tour sur 3.',
        'Les bulbes ont infligé 40 dégâts.',
      ]);
      expect(l.moinsBien, [
        '7 PT non dépensés en tout, aux tours 2 et 3.',
        'Aucun dégât infligé au tour 3.',
        'La défaite s\'est jouée de peu : l\'adversaire n\'avait plus que 12 % de vie.',
      ]);
      expect(l.coupures.length, 2);
      expect(
        l.coupures.first,
        startsWith('Le jeu a interrompu Kassbi au tour 3'),
      );
      expect(l.coupures.last, contains('aux tours 1 et 2'));
      expect(l.bugs, ['Kassbi, tour 2 : Valeur invalide (2 fois)']);
    },
  );
}
