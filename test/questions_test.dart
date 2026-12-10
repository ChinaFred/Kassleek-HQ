import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/stats/stats.dart';
import 'package:kassleek_hq/features/stats/stats_questions.dart';

/// Cas partagés avec le serveur (`functions/test/statsQuestions.test.js`) : logique dupliquée.
final Map fixture = jsonDecode(
  File('functions/test/fixtures/stats-questions.json').readAsStringSync(),
);

Map<String, dynamic> combat(
  String result, {
  int jour = 0,
  int? version,
  num us = 500,
  num them = 500,
  Map? indicators,
  List<int> weapons = const [],
}) => {
  'result': result,
  'type': 0,
  'context': 2,
  'date':
      DateTime.utc(2026, 12, 1).millisecondsSinceEpoch ~/ 1000 + jour * 86400,
  'us': [
    {
      'name': 'A',
      'talent': us,
      'equipment': {'weapons': weapons, 'chips': []},
    },
  ],
  'them': [
    {'talent': them},
  ],
  // Clé de version : le commit ; le numéro n'est qu'un libellé.
  if (version != null) 'aiVersion': {'number': version, 'commit': 'c$version'},
  'indicators': ?indicators,
};

void main() {
  test('fixture : maximum d\'usages par tour', () {
    for (final c in (fixture['maxParTour'] as List).cast<Map>()) {
      final got = maxParTour(c['item'] as Map, c['tp']);
      final want = c['attendu'] as num?;
      if (want == null) {
        expect(got, isNull, reason: c['cas'] as String);
      } else {
        expect(got, closeTo(want, 0.001), reason: c['cas'] as String);
      }
    }
  });

  test('fixture : dégâts par PT', () {
    for (final c in (fixture['degatsParPT'] as List).cast<Map>()) {
      expect(
        degatsParPT(c['item'] as Map, c['stats'] as Map?),
        c['attendu'],
        reason: c['cas'] as String,
      );
    }
  });

  test('fixture : usages des objets portés, comme le serveur', () {
    final u = fixture['usage'] as Map;
    final eq = usageEquipement(
      (u['combats'] as List).cast<Map>(),
      u['poireau'] as String,
    );
    final attendu = u['attendu'] as Map;
    expect(eq.combats, attendu['combats']);
    expect(eq.tours, attendu['tours']);
    // L'app n'affiche que les objets portés au dernier combat ; le serveur les rend tous, avec `equipe`.
    final portes = (attendu['items'] as Map).entries.where(
      (e) => (e.value as Map)['equipe'] == true,
    );
    expect(
      eq.items.map((i) => i.key).toSet(),
      portes.map((e) => e.key).toSet(),
    );
    for (final it in eq.items) {
      final w = (attendu['items'] as Map)[it.key] as Map;
      expect((it.uses, it.tours), (w['uses'], w['tours']));
    }
  });

  test('% du maximum et raisons d\'une valeur absente', () {
    expect(pctDuMax(0.31, 1), 31);
    expect(pctDuMax(0.25, 1 / 3), 75);
    expect(pctDuMax(null, 1), isNull);
    expect(pctDuMax(0.5, null), isNull);
    expect(raisonSansDegats(null, {}), contains('catalogue'));
    expect(raisonSansDegats({'cost': 3}, null), contains('inconnues'));
    expect(raisonSansDegats({'cost': 3}, {}), contains('Pas de dégâts'));
    expect(raisonSansMax({'cost': 6}, 4), contains('plus que les PT'));
  });

  test('questions suggérées : objet le plus utilisé, version en baisse, cause de défaite', () {
    Map ind(int uses, {int? death}) => {
      'turns': 10,
      'turnLimit': false,
      'leeks': [
        {
          'name': 'A',
          'turns': 10,
          'deathTurn': death,
          'uses': {'weapon_1': uses},
        },
      ],
    };
    final fights = [
      combat('win', version: 1, them: 400, indicators: ind(5)),
      combat('loss', version: 2, them: 600, indicators: ind(3, death: 3)),
      combat(
        'loss',
        jour: 1,
        version: 2,
        them: 600,
        indicators: ind(2, death: 8),
      ),
      combat(
        'loss',
        jour: 2,
        version: 2,
        them: 600,
        indicators: ind(2, death: 4),
      ),
    ];
    final q = questionsSuggerees(
      fights: fights,
      leek: 'A',
      catalog: {
        'weapon_1': {'cost': 4, 'maxUses': 2},
      },
      stats: {'tp': 10},
      nomItem: (k) => 'Pistolet',
    );
    // 12 usages / 40 tours = 0,3 par tour ; maximum 2 → 15 %.
    expect(q[0], 'Pistolet : 15 % de son maximum, est-ce bien ?');
    expect(q[1], startsWith('La version 2 fait'));
    expect(q[1], contains('pour la version 1'));
    expect(
      q[2],
      'Je perds surtout par mort au tour 5 ou avant (67 %) : que changer ?',
    );
    // Tous les poireaux : pas de question sur l'équipement ; sans combat : aucune.
    expect(
      questionsSuggerees(
        fights: fights,
        leek: null,
        catalog: const {},
        stats: null,
        nomItem: (k) => k,
      ).length,
      2,
    );
    expect(
      questionsSuggerees(
        fights: const [],
        leek: 'A',
        catalog: const {},
        stats: null,
        nomItem: (k) => k,
      ),
      isEmpty,
    );
  });

  test('périmètre et réponse rangée', () {
    expect(
      libellePerimetre('Kassbi', {'type': 'solo', 'periode': '30 jours'}),
      'Kassbi · Solo · 30 jours',
    );
    expect(
      libellePerimetre('Tous les poireaux', {
        'type': 'équipe',
        'periode': 'tout',
      }),
      'Tous les poireaux · Équipe · Tout',
    );
    final r = reponseDe({
      'verdict': 'peut-être',
      'reponse': 'R',
      'faits': [
        {'texte': 'T', 'chiffre': '31 %', 'n': 42},
      ],
      'limites': ['L', ''],
      'suites': [
        {'type': 'pirater', 'libelle': 'x'},
        {'type': 'ticket-ia', 'libelle': 'Ticket', 'detail': 'D'},
      ],
    });
    expect(r.verdict, 'donnees-insuffisantes');
    expect(r.faits.single.n, 42);
    expect(r.limites, ['L']);
    expect(r.suites.single.type, 'ticket-ia');
  });

  test('comptes de coupures d\'un rapport (cas partagés avec le serveur)', () {
    for (final c in (fixture['comptesCoupures'] as List).cast<Map>()) {
      final got = coupuresDe({
        'fightReport': c['rapport'],
      }, c['poireau'] as String?);
      final want = c['attendu'] as Map?;
      expect(
        got == null
            ? null
            : {
                'ecourtees': got.ecourtees,
                'jeu': got.jeu,
                'nonDistinguees': got.nonDistinguees,
              },
        want,
        reason: '${c['cas']}',
      );
    }
  });
}
