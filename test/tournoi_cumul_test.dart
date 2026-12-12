import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/tournoi_cumul.dart';

/// Cumul de tournois : mêmes bilans que le serveur sur un tournoi, addition de deux, miroirs à part.
void main() {
  final config = {
    'graines': 1,
    'builds': [
      {'nom': 'F'},
      {'nom': 'M'},
    ],
    'profils': [
      {'nom': 'A'},
    ],
    'adversaires': [
      {'build': 'F', 'profil': 'A'},
    ],
  };
  Map<String, dynamic> doc(String f, String m, {int? version}) => {
    'config': config,
    'sha7': 'abc1234',
    'version': ?version,
    'planJson': jsonEncode([
      ['t0-c0', 0, 0, 0, 0],
      ['t0-c1', 1, 0, 0, 0],
      ['t0-c2', 1, 0, 0, 0],
    ]),
    'combatsJson': jsonEncode([
      ['t0-c0', f, 10, 0, 1000, 0],
      ['t0-c1', m, 20, -30, 1000, 0],
    ]),
  };

  test('un tournoi : miroir à part, combat non rendu ignoré', () {
    final t = cumulTournois([doc('n', 'e')]);
    expect(t['miroirs']['r'], 1);
    expect((t['builds'] as List).length, 1);
    final m = (t['builds'] as List).single as Map;
    expect(
      [m['b'], m['r'], m['v'], m['d'], m['n'], m['score']],
      [1, 1, 0, 1, 0, 0],
    );
  });

  test(
    'deux tournois : combats additionnés, nul = demi, médianes sur l\'ensemble',
    () {
      final t = cumulTournois([doc('n', 'e'), doc('l', 'l')]);
      final m = (t['buildAdversaire'] as List).single as Map;
      expect(
        [m['b'], m['a'], m['r'], m['d'], m['n'], m['score'], m['tours']],
        [1, 0, 2, 1, 1, 25, 20],
      );
      expect(t['miroirs']['r'], 2);
    },
  );

  test('signature et version', () {
    expect(
      signatureTournoi(doc('n', 'e')),
      signatureTournoi({
        'config': {...config, 'graines': 9},
      }),
    );
    expect(
      signatureTournoi(doc('n', 'e')) ==
          signatureTournoi({
            'config': {...config, 'profils': []},
          }),
      false,
    );
    expect(versionTournoi(doc('n', 'e', version: 48)), 'v48');
    expect(versionTournoi(doc('n', 'e')), 'commit abc1234');
    expect(
      cumulTournois([
        {'config': config, 'planJson': '{', 'combatsJson': null},
      ])['builds'],
      isEmpty,
    );
  });
}
