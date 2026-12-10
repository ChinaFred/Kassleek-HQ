import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/stats/stats.dart';

/// Combat de test : date en jours depuis le 1er décembre 2026, talents des deux camps, version, indicateurs.
Map<String, dynamic> combat(
  String result, {
  int jour = 0,
  num us = 500,
  num them = 500,
  String leek = 'A',
  int type = 0,
  int context = 2,
  int? version,
  Map? indicators,
  Map? report,
  List<int> chips = const [],
  num? level,
}) => {
  'result': result,
  'type': type,
  'context': context,
  'date':
      DateTime.utc(2026, 12, 1).millisecondsSinceEpoch ~/ 1000 + jour * 86400,
  'us': [
    {
      'name': leek,
      'talent': us,
      'level': ?level,
      'equipment': {'weapons': [], 'chips': chips},
    },
  ],
  'them': [
    {'talent': them},
  ],
  if (version != null) 'aiVersion': {'number': version, 'commit': 'c$version'},
  'indicators': ?indicators,
  'fightReport': ?report,
};

void main() {
  group('journaux à analyser (fixture partagée avec le serveur)', () {
    final Map fixture = jsonDecode(
      File('functions/test/fixtures/report-todo.json').readAsStringSync(),
    );
    test('version du rapport identique des deux côtés', () {
      expect(versionRapport, fixture['versionRapport']);
    });
    test('cas de la fixture', () {
      for (final c in (fixture['cas'] as List).cast<Map>()) {
        expect(
          journalAAnalyser(c['combat'] as Map),
          c['attendu'],
          reason: '${c['cas']}',
        );
      }
    });
    test('ids des combats à analyser, du plus récent au plus ancien', () {
      expect(
        combatsAAnalyser([
          {'id': 1, 'date': 100},
          {
            'id': 2,
            'date': 300,
            'fightReport': {'version': versionRapport},
          },
          {'id': 3, 'date': 200},
          {'date': 400},
          {'id': 4, 'date': 50, 'fightReportUnavailable': true},
        ]),
        [3, 1],
      );
    });
  });

  group(
    'décompte V/N/D et écart au talent (fixture partagée avec le serveur)',
    () {
      final Map fixture = jsonDecode(
        File('functions/test/fixtures/tally-cases.json').readAsStringSync(),
      );
      for (final c in (fixture['cas'] as List).cast<Map>()) {
        test('${c['cas']}', () {
          final a = Agg();
          for (final f in (c['combats'] as List).cast<Map>()) {
            a.add(f['result'] as String?, fightExpected(f));
          }
          final e = c['attendu'] as Map;
          expect(
            [a.wins, a.draws, a.losses, a.unknown, a.rated],
            [e['wins'], e['draws'], e['losses'], e['unknown'], e['rated']],
          );
          expect(a.n, e['wins'] + e['draws'] + e['losses']);
          expect(a.scoreTotal, closeTo((e['score'] as num).toDouble(), 1e-4));
          expect(
            a.expectedTotal,
            closeTo((e['expected'] as num).toDouble(), 1e-4),
          );
        });
      }
    },
  );

  test('résultat inconnu : hors de l\'écart glissant', () {
    final f = [
      for (var i = 0; i < 3; i++) combat('win', jour: i),
      {...combat('win', jour: 3), 'result': null},
    ];
    final s = ecartGlissant(f, 'A');
    expect(s.n, 3);
    expect(s.points.last.y, closeTo(50, 1e-9));
  });

  test('score attendu : talents égaux = 0,5 ; +400 de talent ≈ 0,91', () {
    expect(expectedScore(500, 500), closeTo(0.5, 1e-9));
    expect(expectedScore(900, 500), closeTo(0.909, 1e-3));
  });

  test(
    'agrégat : écart pondéré par le talent, score réel, intervalle à 95 %',
    () {
      final a = Agg()
        ..add('win', fightExpected(combat('win', us: 500, them: 900)))
        ..add('draw', fightExpected(combat('draw')));
      expect(a.n, 2);
      expect(a.score, 0.75);
      expect(
        a.delta,
        closeTo(((1 + 0.5) - (expectedScore(500, 900) + 0.5)) / 2, 1e-9),
      );
      expect(a.indice, isTrue);
      // Marge du serveur (1,96 × √Σ e(1−e)) ramenée à un combat.
      final e = expectedScore(500, 900);
      expect(a.ic95, closeTo(1.96 * sqrt(e * (1 - e) + 0.25) / 2, 1e-9));
      expect((Agg()..add('win', 0.5)).ic95, closeTo(0.98, 1e-9));
      expect((Agg()..add('win', null)).ic95, isNull); // sans talent connu
    },
  );

  test(
    'filtres : test et défi exclus, type exact, période, poireau, tri par date',
    () {
      final all = [
        combat('win', jour: 30),
        combat('win', jour: 5),
        combat('win', jour: 29, context: 0),
        // Défi (rejeu en défi compris) : hors statistiques, comme un test.
        combat('win', jour: 29, context: 1),
        combat('win', jour: 29, type: 1),
        combat('win', jour: 28, leek: 'B'),
      ];
      final now = DateTime.utc(2026, 12, 31);
      expect(filtrer(all, type: 0, jours: 30, now: now).length, 3);
      expect(filtrer(all, type: 0, jours: 10, now: now).length, 2);
      expect(filtrer(all, type: 0, now: now).first['date'], all[1]['date']);
      expect(filtrer(all, type: 0, leek: 'B', now: now).length, 1);
      expect(filtrer(all, type: 1, now: now).length, 1);
      // Tous : solo, fermier et équipe ; battle royale et test exclus.
      expect(
        filtrer([...all, combat('win', type: 3)], type: null, now: now).length,
        4,
      );
      expect(messageFiltreVide(type: null), 'Aucun combat.');
      expect(
        messageFiltreVide(type: 0, jours: 30),
        'Aucun combat solo sur 30 jours. Élargis la période.',
      );
      expect(
        messageFiltreVide(type: 2, leek: 'B'),
        'Aucun combat équipe de B.',
      );
    },
  );

  test('poireaux par nombre de combats, puis par nom', () {
    expect(
      poireauxParCombats([
        combat('win', leek: 'B'),
        combat('win', leek: 'C'),
        combat('win', leek: 'C'),
        combat('win', leek: 'A'),
      ]),
      ['C', 'A', 'B'],
    );
  });

  test('écart glissant : fenêtre pleine dès 20 combats, cumulé en dessous', () {
    // 25 combats à talents égaux : 20 victoires puis 5 défaites.
    final f = [
      for (var i = 0; i < 25; i++) combat(i < 20 ? 'win' : 'loss', jour: i),
    ];
    final s = ecartGlissant(f, 'A');
    expect(s.n, 25);
    expect(s.points.length, 6); // indices 19 à 24
    expect(s.points.first.y, closeTo(50, 1e-9));
    expect(s.points.last.y, closeTo((15 * 50 - 5 * 50) / 20, 1e-9));
    final petit = ecartGlissant(f.take(3).toList(), 'A');
    expect(petit.points.length, 3);
    expect(ecartGlissant(f, 'Z').points, isEmpty);
  });

  test('échantillonnage : régulier, dernier élément gardé', () {
    final l = List.generate(1000, (i) => i);
    final e = echantillonner(l, 300);
    expect(e.length, 300);
    expect(e.first, 0);
    expect(e.last, 999);
    expect(echantillonner([1, 2], 300), [1, 2]);
  });

  test('premier combat de chaque version, talent un point par jour', () {
    final f = [
      combat('win', jour: 0, version: 1, us: 500),
      combat('win', jour: 0, version: 1, us: 510),
      combat('win', jour: 2, version: 2, us: 520),
    ];
    expect(debutsVersions(f).map((v) => v.$1), ['v1', 'v2']);
    final t = evolution(f, 'A', 'talent');
    expect(t.n, 3);
    expect(t.points.map((p) => p.y), [510, 520]);
  });

  test('versions : la plus récente d\'abord, inconnue exclue, 10 au plus', () {
    final f = [
      for (var v = 1; v <= 12; v++) combat('win', jour: v, version: v),
      combat('loss'),
    ];
    final b = bilanVersions(f);
    expect(b.length, 10);
    expect(b.first.number, 12);
    expect(b.every((v) => v.agg.n == 1), isTrue);
  });

  test('tranches d\'écart de talent : bornes', () {
    expect(
      [
        -250,
        -200,
        -150,
        -100,
        -60,
        -50,
        0,
        50,
        60,
        100,
        199,
        200,
      ].map((g) => trancheDe(g.toDouble())),
      [0, 0, 1, 1, 2, 3, 3, 3, 4, 5, 5, 6],
    );
    final t = tranchesTalent([
      combat('win', us: 700, them: 500),
      combat('loss', us: 700, them: 500),
      combat('win', us: 500, them: 500),
    ]);
    expect(t[6].n, 2);
    expect(t[6].score, 0.5);
    expect(t[6].expected, closeTo(expectedScore(700, 500), 1e-9));
    expect(t[3].n, 1);
  });

  test('défaites : mort tôt ou tard, limite de tours loin ou presque', () {
    Map ind({bool limit = false, num? enemy, List<num?> deaths = const []}) => {
      'turnLimit': limit,
      'enemyLifePct': enemy,
      'leeks': [
        for (final d in deaths) {'name': 'A', 'deathTurn': d},
      ],
    };
    final d = partsDefaites([
      combat('loss', indicators: ind(deaths: [7, 4])),
      combat('loss', indicators: ind(deaths: [9])),
      combat('loss', indicators: ind(limit: true, enemy: 60)),
      combat('loss', indicators: ind(limit: true, enemy: 12)),
      combat('loss'),
      combat('win', indicators: ind(deaths: [2])),
    ]);
    expect(
      [d.total, d.mortTot, d.mortTard, d.limiteLoin, d.limitePresque],
      [5, 1, 1, 1, 1],
    );
    expect(d.sansIndicateurs, 1);
    expect(d.classees, 4);
  });

  test('gaspillage : tours sous les PT max, coupures du poireau et de ses bulbes, en deux sortes', () {
    Map ind(String leek, int turns, int under) => {
      'turns': 20,
      'leeks': [
        {'name': leek, 'turns': turns, 'tpUnder': under},
      ],
    };
    final report = {
      'searchCuts': [
        {'who': 'A', 'count': 2},
        {'who': 'Bulbe (bulbe de A)', 'count': 1},
        {'who': 'B', 'count': 5},
      ],
      'gameCuts': [
        {'who': 'A', 'turn': 3},
      ],
    };
    final f = [
      combat('win', version: 3, indicators: ind('A', 10, 2), report: report),
      combat('loss', version: 3, indicators: ind('A', 10, 3)),
      combat('loss', indicators: ind('A', 10, 10)), // version inconnue
    ];
    final g = gaspillageParVersion(f, leek: 'A').single;
    expect(g.number, 3);
    expect(g.combats, 2);
    expect(g.partSous, 0.25);
    expect(g.analyses, 1);
    expect([g.ecourtees, g.jeu, g.nonDistinguees], [3, 1, 0]);
    expect(coupuresDe(f[0]), (ecourtees: 8, jeu: 1, nonDistinguees: 0));
    expect(coupuresDe(f[1]), isNull);
  });

  test(
    'équipement : usage par tour pendant le port, item jamais utilisé repéré',
    () {
      Map ind(Map uses) => {
        'turns': 10,
        'leeks': [
          {'name': 'A', 'turns': 10, 'uses': uses},
        ],
      };
      final f = [
        combat('win', chips: [1], indicators: ind({'chip_1': 5})),
        combat(
          'win',
          chips: [1, 2],
          indicators: ind({'chip_1': 5, 'weapon_9': 3}),
        ),
      ];
      final e = usageEquipement(f, 'A');
      expect(e.combats, 2);
      expect(e.tours, 20);
      expect(e.items.map((i) => i.key), ['chip_1', 'chip_2']);
      expect(e.items.first.parTour, 0.5);
      final jamais = e.items.last;
      expect([jamais.uses, jamais.tours, jamais.equipe], [0, 10, true]);
    },
  );

  test('résumé pour Claude : filtres, groupes avec leur n, sans équipement en mode Tous', () {
    final f = [for (var i = 0; i < 3; i++) combat('win', jour: i, version: 1)];
    final r = resumePourClaude(
      fights: f,
      leek: null,
      type: 0,
      jours: 30,
      nomItem: (k) => k,
    );
    expect(r['filtres'], {
      'poireau': 'tous',
      'type': 'solo',
      'periode': '30 jours',
    });
    expect(r['combats'], 3);
    expect((r['versions'] as List).single, containsPair('n', 3));
    expect(r.containsKey('equipement'), isFalse);
    expect(
      resumePourClaude(
        fights: f,
        leek: 'A',
        type: 0,
        jours: null,
        nomItem: (k) => k,
      ).containsKey('equipement'),
      isTrue,
    );
  });

  test(
    'constats : nouveau format lu, ancien format (texte) signalé par null',
    () {
      final c = constatsDe({
        'constats': [
          {
            'texte': 'T',
            'chiffre': '-6 pts',
            'confiance': 'forte',
            'action': 'X',
            'cible': 'versions',
          },
          {'texte': 'U', 'confiance': '?', 'cible': '?'},
        ],
      });
      expect(c!.length, 2);
      expect(c.first.chiffre, '-6 pts');
      expect([c.last.confiance, c.last.cible], ['indice', 'aucune']);
      expect(constatsDe({'text': '## Faits'}), isNull);
      expect(constatsDe(null), isNull);
    },
  );

  test('seuls nos poireaux comptent, regroupés par compte', () {
    final comptes = comptesDe(
      [
        {'farmerId': 2, 'name': 'Zed'},
        {'farmerId': 1, 'name': 'Alpha'},
        {'farmerId': 3, 'name': 'Vide'},
      ],
      [
        {'farmerId': 1, 'name': 'B'},
        {'farmerId': 1, 'name': 'A'},
        {'farmerId': 2, 'name': 'C'},
      ],
    );
    expect([for (final c in comptes) c.nom], ['Alpha', 'Zed']);
    expect(comptes.first.poireaux, ['A', 'B']);
    final fights = [combat('win', leek: 'A'), combat('win', leek: 'Allie')];
    expect(poireauxParCombats(fights, parmi: {'A', 'B'}), ['A']);
    expect(
      filtrer(fights, type: 0, parmi: {'A', 'B'}, now: DateTime.now()).length,
      1,
    );
  });
  test('versions par commit : une version sans numéro n\'est pas perdue', () {
    Map<String, dynamic> f(int date, String? commit, [int? n]) => {
      'type': 0,
      'context': 2,
      'date': date,
      'result': 'win',
      'usNames': ['A'],
      'aiVersion': commit == null ? null : {'commit': commit, 'number': n},
    };
    final all = [
      f(1, 'aaa1111', 21),
      f(2, 'bbb2222', 23),
      f(3, 'bbb2222', 23),
      f(4, 'ccc3333'), // version sans numéro
      f(5, null),
    ];
    final now = DateTime.now();
    expect(filtrer(all, type: 0, version: 'bbb2222', now: now).length, 2);
    expect(
      filtrer(all, type: 0, version: 'ccc3333', now: now).single['date'],
      4,
    );
    expect(filtrer(all, type: 0, now: now).length, 5);
    expect(versionsPresentes(all), [
      (cle: 'ccc3333', libelle: 'version ccc3333', n: 1),
      (cle: 'bbb2222', libelle: 'version 23', n: 2),
      (cle: 'aaa1111', libelle: 'version 21', n: 1),
    ]);
    expect(bilanVersions(all).map((v) => v.libelle), [
      'version ccc3333',
      'version 23',
      'version 21',
    ]);
    expect(gaspillageParVersion(all).first.cle, 'ccc3333');
  });

  test('combats allégés : mêmes statistiques que les documents entiers', () {
    // Documents tels que le serveur les écrit : champs que les statistiques ne lisent pas compris.
    Map<String, dynamic> entier(Map<String, dynamic> f) => {
      ...f,
      'ownerUid': 'u',
      'farmerId': 7,
      'usNames': ['A'],
      'seed': 12,
      'us': [
        for (final l in f['us'] as List)
          {
            ...l as Map,
            'id': 1,
            'farmerId': 7,
            'stats': {'life': 900, 'tp': 14},
          },
      ],
      'them': [
        for (final l in f['them'] as List)
          {
            ...l as Map,
            'name': 'X',
            'level': 80,
            'stats': {'life': 800},
            'equipment': {'weapons': [], 'chips': []},
          },
      ],
      'aiVersion': {
        ...?f['aiVersion'] as Map?,
        'subject': 'feat: sujet',
        'version': 'Une phrase pour un humain.',
        'from': 'journal',
      },
    };
    final rapport = {
      'version': versionRapport,
      'searchCuts': [
        {'who': 'A', 'count': 2},
      ],
      'gameCuts': [
        {'who': 'A (bulbe de A)', 'turn': 4},
      ],
      'tp': [
        {'who': 'A', 'turns': 10, 'tpLost': 6},
      ],
    };
    Map ind(int? mort, {bool limite = false, num ennemi = 0}) => {
      'version': 1,
      'turns': 12,
      'turnLimit': limite,
      'enemyLifePct': ennemi,
      'leeks': [
        {
          'name': 'A',
          'deathTurn': mort,
          'tpUnder': 3,
          'turns': 12,
          'uses': {'chip_1': 4, 'weapon_2': 6},
          'dmgOut': 300,
          'tpAvg': 9.5,
        },
      ],
    };
    final full = [
      entier(
        combat(
          'win',
          jour: 1,
          version: 1,
          indicators: ind(null),
          report: rapport,
          chips: [1],
          level: 50,
        ),
      ),
      entier(
        combat(
          'loss',
          jour: 2,
          us: 480,
          them: 560,
          version: 1,
          indicators: ind(3),
          level: 51,
        ),
      ),
      entier({
        ...combat(
          'loss',
          jour: 3,
          type: 1,
          version: 2,
          indicators: ind(null, limite: true, ennemi: 30),
          report: {
            'version': 2,
            'cuts': [
              {'who': 'A', 'count': 1},
            ],
            'interruptions': [
              {'who': 'A', 'count': 2},
            ],
          },
        ),
        'usFarmerTalent': 900,
        'themFarmerTalent': 950,
      }),
      entier({
        ...combat('draw', jour: 4, version: 2, chips: [1, 3]),
        'fightReportUnavailable': true,
      }),
    ];
    for (final (i, f) in full.indexed) {
      f['id'] = 100 + i;
    }
    final leger = [for (final f in full) combatPourStats(f)];
    expect(jsonEncode(leger).length, lessThan(jsonEncode(full).length));
    for (final leek in [null, 'A']) {
      String resume(List<Map<String, dynamic>> f) => jsonEncode(
        resumePourClaude(
          fights: f,
          leek: leek,
          type: null,
          jours: null,
          nomItem: (k) => k,
        ),
      );
      expect(resume(leger), resume(full), reason: 'poireau $leek');
    }
    expect(combatsAAnalyser(leger), combatsAAnalyser(full));
    expect(
      versionsPresentes(leger).toString(),
      versionsPresentes(full).toString(),
    );
  });
}
