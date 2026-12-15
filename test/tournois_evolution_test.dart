import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/tournois_evolution.dart';
import 'package:kassleek_hq/features/combats/tournois_jeu.dart';

Map<String, dynamic> ligne(
  int manche,
  int nuit,
  int fermier,
  int position, {
  int mode = 1,
  String semaine = '2026-12-07',
  bool absent = false,
}) => {
  'roundId': manche,
  'round': 1,
  'night': nuit,
  'farmerId': fermier,
  'mode': mode,
  'week': semaine,
  'position': absent ? null : position,
  'participants': 161,
  'score': 0.685,
  'talent': 1628,
  'absent': absent,
};

void main() {
  test('devanceDe : part des participants derrière nous, premier = 100, dernier = 0', () {
    expect(devanceDe({'position': 1, 'participants': 161}), 100);
    expect(devanceDe({'position': 161, 'participants': 161}), 0);
    expect(
      devanceDe({'position': 11, 'participants': 161}),
      closeTo(93.75, 0.01),
    );
    expect(devanceDe({'position': 11}), isNull);
  });

  test('manchesDe : manches du mode dans l\'ordre du temps, absents et autres modes écartés', () {
    final m = manchesDe([
      ligne(25, 4, 98285, 20, semaine: '2026-12-14'),
      ligne(19, 4, 98285, 11),
      ligne(19, 4, 17875, 9),
      ligne(19, 1, 98285, 30),
      ligne(21, 4, 98285, 56, mode: 2),
      ligne(7, 4, 98285, 0, semaine: '2026-11-23', absent: true),
    ], 1);
    expect(m.map((x) => x.id), [19, 25]);
    expect(m.first.finale(17875)!['position'], 9);
    expect(m.first.nuits[1]![98285]!['position'], 30);
    expect(m.last.finale(17875), isNull);
  });

  test('valeurDe, jourCourt et rangTexte', () {
    final l = ligne(19, 4, 98285, 11);
    expect(valeurDe(l, MesureTournoi.score), closeTo(68.5, 0.001));
    expect(valeurDe(l, MesureTournoi.talent), 1628);
    expect(jourCourt('2026-12-07'), '7 déc.');
    expect(rangTexte(1, 161), '1er sur 161');
    expect(rangTexte(11, null), '11e');
  });

  test(
    'bilanTournois : tournois terminés seulement, moyenne et meilleur stade',
    () {
      final b = bilanTournois([
        {'wins': 2, 'done': true},
        {'wins': 4, 'done': true},
        {'wins': 1, 'done': false},
      ]);
      expect(b.n, 2);
      expect(b.moyenne, 3);
      expect(stadesTournoi[b.meilleur], 'Finale');
    },
  );
}
