import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/stats/stats.dart';
import 'package:kassleek_hq/features/stats/stats_jours.dart';
import 'package:kassleek_hq/features/stats/stats_questions.dart';

import 'stats_reference.dart' as ref;

/// Totaux par jour (`statsJours`) : les calculs de l'app sur les groupes des documents du jour donnent les mêmes
/// résultats que l'ancien calcul sur la liste des combats (`stats_reference.dart`), pour toutes les combinaisons de
/// filtres. Fixtures du serveur : `stats-fights.json` (les combats) et `stats-days.json` (`dayAggregate` de chaque jour).

final Map _combatsFixture = jsonDecode(
  File('functions/test/fixtures/stats-fights.json').readAsStringSync(),
);
final Map _joursFixture = jsonDecode(
  File('functions/test/fixtures/stats-days.json').readAsStringSync(),
);

/// Combats tels que l'écran les lisait : terminés (`status == done`) et datés.
final _combats = [
  for (final f in (_combatsFixture['combats'] as List).cast<Map>())
    if (f['status'] == 'done' && f['date'] is num) f.cast<String, dynamic>(),
];

/// Documents du jour de la fixture, tels que Firestore les rend (en-tête et groupes).
List<Map<String, dynamic>> _documents() => [
  for (final e in (_joursFixture['jours'] as Map).entries)
    {
      'jour': e.key,
      'schema': _joursFixture['schema'],
      ...(e.value as Map).cast<String, dynamic>(),
    },
];

StatsPeriode _periode(String? depuis) {
  final p = StatsPeriode();
  for (final d in _documents()) {
    if (depuis == null || (d['jour'] as String).compareTo(depuis) >= 0) {
      p.ajouterJour(d);
    }
  }
  return p;
}

/// Égalité de deux valeurs (cartes converties en listes et maps), nombres à 1e-9 près (relatif au-delà de 1).
void _memes(Object? a, Object? b, String ou) {
  if (a is num && b is num) {
    final tol = 1e-9 * (a.abs() > 1 ? a.abs() : 1);
    if ((a - b).abs() > tol) fail('$ou : $a ≠ $b');
  } else if (a is List && b is List) {
    if (a.length != b.length) {
      fail('$ou : ${a.length} éléments ≠ ${b.length}\n$a\n$b');
    }
    for (var i = 0; i < a.length; i++) {
      _memes(a[i], b[i], '$ou[$i]');
    }
  } else if (a is Map && b is Map) {
    final ka = a.keys.map((k) => '$k').toSet(),
        kb = b.keys.map((k) => '$k').toSet();
    if (ka.length != kb.length || !ka.containsAll(kb)) {
      fail('$ou : clés $ka ≠ $kb');
    }
    for (final k in a.keys) {
      _memes(a[k], b[k], '$ou.$k');
    }
  } else if (a != b) {
    fail('$ou : $a ≠ $b');
  }
}

Object _serie(Serie s) => {
  'leek': s.leek,
  'n': s.n,
  'points': [
    for (final p in s.points) [p.x, p.y],
  ],
};

Object _agg(Agg a) => [
  a.wins,
  a.draws,
  a.losses,
  a.unknown,
  a.rated,
  a.scoreTotal,
  a.expectedTotal,
  a.ic95 ?? 'null',
];

Object _bilans(List<BilanVersion> l) => [
  for (final b in l)
    [b.cle, b.libelle, b.number ?? 'null', b.debut, _agg(b.agg)],
];

Object _defaites(Defaites d) => [
  d.total,
  d.mortTot,
  d.mortTard,
  d.limiteLoin,
  d.limitePresque,
  d.sansIndicateurs,
];

Object _gaspillages(List<Gaspillage> l) => [
  for (final g in l)
    [
      g.cle,
      g.libelle,
      g.debut,
      g.combats,
      g.tours,
      g.toursSous,
      g.analyses,
      g.ecourtees,
      g.jeu,
      g.nonDistinguees,
    ],
];

Object _usage(UsageEquipement u) => {
  'combats': u.combats,
  'tours': u.tours,
  'items': [
    for (final it in u.items) [it.key, it.uses, it.tours, it.equipe],
  ],
};

Object _versions(List<VersionPresente> l) => [
  for (final v in l) [v.cle, v.libelle, v.n],
];

Object _debuts(List<(String, double)> l) => [
  for (final (v, x) in l) [v, x],
];

void main() {
  test('schéma des documents du jour identique des deux côtés', () {
    expect(schemaStatsJours, _joursFixture['schema']);
  });

  test('jour civil de Paris : celui du serveur pour chaque combat, minuit et changements d\'heure', () {
    var n = 0;
    for (final d in _documents()) {
      for (final g in (d['groupes'] as List).cast<Map>()) {
        for (final t in (g['combats'] as Map)['t'] as List) {
          expect(jourParis(t as num), d['jour'], reason: '$t');
          n++;
        }
      }
    }
    expect(n, greaterThan(280));
    int s(DateTime d) => d.millisecondsSinceEpoch ~/ 1000;
    expect(jourParis(s(DateTime.utc(2026, 12, 9, 22, 59, 59))), '2026-12-09');
    expect(jourParis(s(DateTime.utc(2026, 12, 9, 23))), '2026-12-10');
    expect(jourParis(s(DateTime.utc(2026, 7, 1, 21, 59, 59))), '2026-07-01');
    expect(jourParis(s(DateTime.utc(2026, 7, 1, 22))), '2026-07-02');
    // Passage à l'heure d'été le 29 mars 2026 à 1 h UTC, retour le 25 octobre à 1 h UTC.
    expect(jourParis(s(DateTime.utc(2026, 3, 28, 22, 59))), '2026-03-28');
    expect(jourParis(s(DateTime.utc(2026, 3, 28, 23))), '2026-03-29');
    expect(jourParis(s(DateTime.utc(2026, 3, 29, 21, 59))), '2026-03-29');
    expect(jourParis(s(DateTime.utc(2026, 3, 29, 22))), '2026-03-30');
    expect(jourParis(s(DateTime.utc(2026, 10, 25, 21, 59))), '2026-10-25');
    expect(jourParis(s(DateTime.utc(2026, 10, 25, 23))), '2026-10-26');
    // Heure d'hiver revenue : 22 h 30 UTC = 23 h 30 à Paris, encore le 25.
    expect(jourParis(s(DateTime.utc(2026, 10, 25, 22, 30))), '2026-10-25');
    expect(jourParis(s(DateTime.utc(2026, 11, 5, 22, 30))), '2026-11-05');
    expect(jourParis(s(DateTime.utc(2026, 12, 31, 23, 30))), '2027-01-01');
  });

  test('période : aujourd\'hui et les N jours civils pleins qui précèdent', () {
    expect(premierJour(DateTime.utc(2026, 12, 9, 20), 2), '2026-12-07');
    // 23 h 30 UTC le 9 : déjà le 10 à Paris.
    expect(premierJour(DateTime.utc(2026, 12, 9, 23, 30), 30), '2026-11-10');
    expect(premierJour(DateTime.utc(2027, 1, 2, 12), 90), '2026-10-04');
    expect(premierJour(DateTime.utc(2026, 3, 1, 12), 1), '2026-02-28');
  });

  test(
    'documents : schéma inconnu ignoré, jour remplacé, jours des combats',
    () {
      final docs = _documents();
      final p = StatsPeriode()
        ..ajouterJour(docs[0])
        ..ajouterJour(docs[0]);
      final n = nombreCombats(p.groupes(type: null));
      expect(n, docs[0]['combats']);
      p.ajouterJour({...docs[1], 'schema': schemaStatsJours + 1});
      expect(nombreCombats(p.groupes(type: null)), n);
      expect(p.ignores, {docs[1]['jour']: schemaStatsJours + 1});
      p.ajouterJour(docs[1]);
      expect(p.ignores, isEmpty);
      final id =
          ((docs[1]['groupes'] as List).first['combats'] as Map)['id'][0];
      expect(p.joursDe([id as int]), {docs[1]['jour']});
      p
        ..retirerJour(docs[0]['jour'] as String)
        ..retirerJour(docs[1]['jour'] as String);
      expect(p.vide, isTrue);
    },
  );

  test('cartes, versions, poireaux, journaux à analyser, résumé et questions : comme sur la liste des combats', () {
    final comptes = (_combatsFixture['comptes'] as List).cast<Map>();
    final nos = {
      for (final c in comptes) ...(c['poireaux'] as List).cast<String>(),
    };
    final perimetres = <(String, String?, Set<String>)>[
      ('tous', null, nos),
      for (final c in comptes)
        (
          'compte ${c['nom']}',
          null,
          (c['poireaux'] as List).cast<String>().toSet(),
        ),
      for (final l in nos) (l, l, nos),
    ];
    final versions = <String?>[
      null,
      ...{for (final f in _combats) ref.cleVersion(f)},
    ];
    // Catalogue fictif : tous les plafonds de `maxParTour` servent.
    final cles = {
      for (final d in _documents())
        for (final g in (d['groupes'] as List).cast<Map>())
          for (final p in (g['poireaux'] as List).cast<Map>())
            for (final it in ((p['usage'] as Map)['items'] as List).cast<Map>())
              it['cle'] as String,
    };
    final catalogue = <String, dynamic>{
      for (final (i, k) in cles.indexed)
        k: {'cost': 2 + i % 5, 'cooldown': i % 3, 'maxUses': i % 4},
    };
    final maintenant = DateTime.utc(2026, 12, 9, 20);
    final periodes = <(int?, String?)>[
      (null, null),
      (2, premierJour(maintenant, 2)),
    ];
    var combinaisons = 0, combatsVus = 0;
    for (final (jours, depuis) in periodes) {
      final periode = _periode(depuis);
      for (final type in [null, 0, 1, 2]) {
        for (final (nom, leek, parmi) in perimetres) {
          for (final version in versions) {
            final ou = '$nom · sorte $type · version $version · période $jours';
            final g = periode.groupes(
              type: type,
              leek: leek,
              parmi: parmi,
              version: version,
            );
            final f = ref.filtrer(
              _combats,
              type: type,
              depuis: depuis,
              leek: leek,
              parmi: parmi,
              version: version,
            );
            combinaisons++;
            combatsVus += f.length;
            expect(nombreCombats(g), f.length, reason: ou);
            _memes(
              _versions(versionsPresentes(g)),
              _versions(ref.versionsPresentes(f)),
              '$ou · versions présentes',
            );
            final leeks = poireauxParCombats(g, parmi: parmi);
            _memes(
              leeks,
              ref.poireauxParCombats(f, parmi: parmi),
              '$ou · poireaux',
            );
            _memes(
              _debuts(debutsVersions(g)),
              _debuts(ref.debutsVersions(f)),
              '$ou · débuts des versions',
            );
            for (final l in leek == null ? leeks : [leek]) {
              _memes(
                _serie(ecartGlissant(g, l)),
                _serie(ref.ecartGlissant(f, l)),
                '$ou · carte 1 $l',
              );
              for (final champ in ['talent', 'level']) {
                _memes(
                  _serie(evolution(g, l, champ)),
                  _serie(ref.evolution(f, l, champ)),
                  '$ou · carte 2 $champ $l',
                );
              }
              _memes(
                _usage(usageEquipement(g, l)),
                _usage(ref.usageEquipement(f, l)),
                '$ou · carte 7 $l',
              );
            }
            _memes(
              _bilans(bilanVersions(g)),
              _bilans(ref.bilanVersions(f)),
              '$ou · carte 3',
            );
            _memes(
              [
                for (final t in tranchesTalent(g))
                  [t.n, t.score ?? 'null', t.expected ?? 'null', t.indice],
              ],
              [
                for (final a in ref.tranchesTalent(f))
                  [a.n, a.score ?? 'null', a.expected ?? 'null', a.indice],
              ],
              '$ou · carte 4',
            );
            _memes(
              _defaites(partsDefaites(g)),
              _defaites(ref.partsDefaites(f)),
              '$ou · carte 5',
            );
            for (final w in {null, leek}) {
              _memes(
                _gaspillages(gaspillageParVersion(g, leek: w)),
                _gaspillages(ref.gaspillageParVersion(f, leek: w)),
                '$ou · carte 6 $w',
              );
            }
            _memes(
              combatsAAnalyser(g),
              ref.combatsAAnalyser(f),
              '$ou · journaux à analyser',
            );
            String nomItem(String k) => 'item $k';
            _memes(
              resumePourClaude(
                groupes: g,
                leek: leek,
                parmi: parmi,
                type: type,
                jours: jours,
                nomItem: nomItem,
              ),
              ref.resumePourClaude(
                fights: f,
                leek: leek,
                parmi: parmi,
                type: type,
                jours: jours,
                nomItem: nomItem,
              ),
              '$ou · résumé pour Claude',
            );
            for (final (cat, stats) in [
              (const <String, dynamic>{}, null),
              (catalogue, {'tp': 14}),
            ]) {
              expect(
                questionsSuggerees(
                  groupes: g,
                  leek: leek,
                  catalog: cat,
                  stats: stats,
                  nomItem: nomItem,
                ),
                ref.questionsSuggerees(
                  fights: f,
                  leek: leek,
                  catalog: cat,
                  stats: stats,
                  nomItem: nomItem,
                ),
                reason: '$ou · questions suggérées',
              );
            }
          }
        }
      }
    }
    expect(
      combinaisons,
      periodes.length * 4 * perimetres.length * versions.length,
    );
    expect(combinaisons, greaterThanOrEqualTo(256));
    expect(combatsVus, greaterThan(6000));
  });
}
