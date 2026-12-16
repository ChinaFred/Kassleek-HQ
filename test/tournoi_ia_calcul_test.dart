import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/tournoi_ia_calcul.dart';

/// Ligne de `aiTournamentResults` : une nuit d'une manche pour un compte.
Map<String, dynamic> ligne(
  int manche,
  int numero,
  int nuit,
  int fermier, {
  int mode = 1,
  String semaine = '2026-12-07',
  int position = 10,
  int fights = 100,
  double score = 0.7,
  bool absent = false,
}) => {
  'roundId': manche,
  'round': numero,
  'night': nuit,
  'farmerId': fermier,
  'mode': mode,
  'week': semaine,
  'position': absent ? null : position,
  'participants': 161,
  'fights': fights,
  'score': score,
  if (absent) 'absent': true,
};

void main() {
  test('scorePondere : moyenne des nuits pondérée par leurs combats', () {
    // Kassbinette, Battle royale du 7 déc. : le score de Leek Wars n'est pas (V + N/2) / combats.
    final s = scorePondere([
      {'score': 0.54532164, 'fights': 190},
      {'score': 0.61944443, 'fights': 120},
      {'score': 0.5555556, 'fights': 200},
      {'score': 0.5388889, 'fights': 200},
    ])!;
    expect(s.combats, 710);
    expect(s.score, closeTo(0.5589, 0.0001));
    expect(
      scorePondere([
        {'score': 0.5, 'fights': 0},
      ]),
      isNull,
    );
  });

  test('verdict : pareil sous la marge d\'erreur combinée, sinon mieux ou moins bien', () {
    // Marge 1,96·√(0,25/200 + 0,25/200) ≈ 9,8 points.
    expect(verdict(0.55, 200, 0.5, 200), Verdict.pareil);
    expect(verdict(0.62, 200, 0.5, 200), Verdict.mieux);
    expect(verdict(0.38, 200, 0.5, 200), Verdict.moinsBien);
    // Sur 2 000 combats, 5 points d'écart dépassent la marge (≈ 3,1 points).
    expect(verdict(0.55, 2000, 0.5, 2000), Verdict.mieux);
  });

  test('manchesIa : tri par semaine et numéro, rang du mode dans la semaine, absents écartés', () {
    final m = manchesIa([
      ligne(24, 6, 1, 1, mode: 5),
      ligne(22, 4, 1, 1, mode: 5),
      ligne(19, 1, 4, 1),
      ligne(19, 1, 4, 2, absent: true),
      ligne(25, 1, 1, 1, semaine: '2026-12-14'),
    ]);
    expect(m.map((x) => x.id), [19, 22, 24, 25]);
    expect(m[1].rangMode, 1);
    expect(m[2].rangMode, 2);
    expect(m[2].etiquette(maintenant: DateTime(2026, 12, 16)), '7 déc. (2)');
    expect(m[0].lignes.keys, [1]);
    expect(m[0].finie, isTrue);
    expect(m[3].finie, isFalse);
  });

  test('manchePrecedente : même mode et même rang d\'apparition, semaine juste avant', () {
    final m = manchesIa([
      ligne(10, 4, 1, 1, mode: 5, semaine: '2026-11-30'),
      ligne(12, 6, 1, 1, mode: 5, semaine: '2026-11-30'),
      ligne(22, 4, 1, 1, mode: 5),
      ligne(24, 6, 1, 1, mode: 5),
      ligne(19, 1, 1, 1),
    ]);
    final semaines = ['2026-11-23', '2026-11-30', '2026-12-07'];
    MancheIa id(int i) => m.firstWhere((x) => x.id == i);
    expect(manchePrecedente(id(22), m, semaines)?.id, 10);
    expect(manchePrecedente(id(24), m, semaines)?.id, 12);
    expect(manchePrecedente(id(19), m, semaines), isNull);
    expect(manchePrecedente(id(10), m, semaines), isNull);
  });

  test('semainesTournoi et semaineEnCours', () {
    final general = [
      {'week': '2026-11-30', 'finished': true},
      {'week': '2026-12-14', 'finished': false},
    ];
    final resultats = [ligne(19, 1, 4, 1), ligne(24, 6, 3, 1, mode: 5)];
    expect(semainesTournoi(resultats, general), [
      '2026-11-30',
      '2026-12-07',
      '2026-12-14',
    ]);
    final m = manchesIa(resultats);
    expect(semaineEnCours('2026-11-30', general, m), isFalse);
    expect(semaineEnCours('2026-12-14', general, m), isTrue);
    // Manche 6 sans nuit 4, pas de classement général : en cours.
    expect(semaineEnCours('2026-12-07', general, m), isTrue);
    // Leek Wars dit la semaine finie : une nuit manquante au relevé n'y change rien.
    expect(
      semaineEnCours('2026-12-07', [
        {'week': '2026-12-07', 'finished': true},
      ], m),
      isFalse,
    );
  });

  test('rangManche : rang final, sinon après les nuits relevées', () {
    expect(
      rangManche({
        4: {'position': 9, 'participants': 161},
      }),
      '9e sur 161',
    );
    expect(
      rangManche({
        1: {'position': 7, 'participants': 152},
        2: {'position': 11, 'participants': 154},
      }),
      'après 2 nuits sur 4 : 11e sur 154',
    );
    expect(rangTexte(1, 161), '1er sur 161');
  });

  test('texteGeneral : rang, points et manches jouées', () {
    expect(
      texteGeneral({
        'position': 56,
        'participants': 170,
        'total': 635,
        'places': {'1': 11, '2': 96, '3': 56, '4': 84, '5': 33, '6': 77},
      }),
      '56e sur 170 · 635 points · 6 manches sur 6',
    );
    expect(
      texteGeneral({
        'position': 154,
        'participants': 161,
        'total': 56,
        'places': {'6': 99},
      }),
      '154e sur 161 · 56 points · 1 manche sur 6 jouée',
    );
    expect(texteGeneral(null), 'pas encore classé');
  });

  test('adversaire, trierCombats et dates', () {
    expect(adversaire('Farmer@129773'), 'éleveur masqué');
    expect(adversaire('tagadanar'), 'tagadanar');
    expect(adversaire(null), isNull);
    final t = trierCombats([
      {'id': 1, 'result': 'win', 'date': 30},
      {'id': 2, 'result': 'loss', 'date': 10},
      {'id': 3, 'result': 'loss', 'date': 20},
      {'id': 4, 'result': 'draw', 'date': 40},
    ]);
    expect(t.map((f) => f['id']), [3, 2, 4, 1]);
    final ici = DateTime(2026, 12, 16);
    expect(
      dateHeure(DateTime(2026, 12, 16, 8, 4), maintenant: ici),
      '16/12 08:04',
    );
    expect(
      dateHeure(DateTime(2025, 1, 2, 8, 4), maintenant: ici),
      '02/01/2025 08:04',
    );
    expect(jourCourt('2026-12-07', maintenant: ici), '7 déc.');
    expect(jourCourt('2025-12-07', maintenant: ici), '7 déc. 2025');
  });
}
