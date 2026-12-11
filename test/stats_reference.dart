/// Ancien calcul de l'écran Statistiques sur la liste des combats (`fights`), gardé comme référence des tests : les
/// calculs de l'app sur les documents du jour (`lib/features/stats/stats.dart`) doivent donner les mêmes résultats
/// (`test/stats_jours_test.dart`). Repris tel quel de l'app d'avant les totaux par jour, sauf trois départages devenus
/// explicites, les mêmes que ceux de l'app et du serveur :
/// - à date égale, les combats sont rangés par id (le tri de Dart n'est pas stable) ;
/// - à usage par tour égal, les items de la carte 7 sont rangés par clé ;
/// - à date de premier combat égale, la version la plus récemment apparue passe devant, dans la liste déroulante comme
///   dans les cartes 3 et 6.
/// Et deux règles de la conception par jour : la période est faite de jours civils de Paris, le point par jour de la
/// carte 2 aussi.
library;

import 'dart:math';

import 'package:kassleek_hq/features/stats/stats.dart'
    hide
        versionsPresentes,
        poireauxParCombats,
        ecartGlissant,
        debutsVersions,
        evolution,
        bilanVersions,
        tranchesTalent,
        partsDefaites,
        combatsAAnalyser,
        gaspillageParVersion,
        usageEquipement,
        resumePourClaude;
import 'package:kassleek_hq/features/stats/stats_jours.dart';
import 'package:kassleek_hq/features/stats/stats_questions.dart'
    hide questionsSuggerees;

export 'package:kassleek_hq/features/stats/stats.dart'
    hide
        versionsPresentes,
        poireauxParCombats,
        ecartGlissant,
        debutsVersions,
        evolution,
        bilanVersions,
        tranchesTalent,
        partsDefaites,
        combatsAAnalyser,
        gaspillageParVersion,
        usageEquipement,
        resumePourClaude;
export 'package:kassleek_hq/features/stats/stats_questions.dart'
    hide questionsSuggerees;

/// Score attendu (formule de type Elo, 400 points) : probabilité de victoire attendue.
double expectedScore(num usTalent, num themTalent) =>
    1 / (1 + pow(10, (themTalent - usTalent) / 400));

double? _avgTalent(List? side) {
  final t = (side ?? [])
      .map((x) => (x as Map?)?['talent'])
      .whereType<num>()
      .where((v) => v.isFinite)
      .toList();
  return t.isEmpty ? null : t.reduce((a, b) => a + b) / t.length;
}

/// Talents des deux camps avant le combat (nous, eux) : ceux des fermiers pour un combat fermier, sinon la moyenne des
/// talents connus des poireaux de chaque camp. Null si l'un manque. Même règle que `talentsOf` (serveur).
(double, double)? talentsDe(Map f) {
  if (f['type'] == 1) {
    final us = f['usFarmerTalent'], them = f['themFarmerTalent'];
    return us is num && them is num && us.isFinite && them.isFinite
        ? (us.toDouble(), them.toDouble())
        : null;
  }
  final us = _avgTalent(f['us'] as List?),
      them = _avgTalent(f['them'] as List?);
  return us == null || them == null ? null : (us, them);
}

double? fightExpected(Map f) {
  final t = talentsDe(f);
  return t == null ? null : expectedScore(t.$1, t.$2);
}

double? ecartTalent(Map f) {
  final t = talentsDe(f);
  return t == null ? null : t.$1 - t.$2;
}

DateTime? dateDe(Map f) {
  final d = f['date'];
  return d is num
      ? DateTime.fromMillisecondsSinceEpoch(d.toInt() * 1000)
      : null;
}

List<String> nomsDe(Map f) => [
  for (final x in (f['us'] as List?) ?? const [])
    if ((x as Map)['name'] is String) x['name'] as String,
];

Map? notrePoireau(Map f, String leek) => ((f['us'] as List?) ?? const [])
    .cast<Map>()
    .where((x) => x['name'] == leek)
    .firstOrNull;

Map? indicateursPoireau(Map f, String leek) =>
    (((f['indicators'] as Map?)?['leeks'] as List?) ?? const [])
        .cast<Map>()
        .where((l) => l['name'] == leek)
        .firstOrNull;

/// Combats d'abord rangés par date, puis par id.
int _parDateId(Map a, Map b) {
  final d = ((a['date'] as num?) ?? 0).compareTo((b['date'] as num?) ?? 0);
  return d != 0
      ? d
      : ((a['id'] as num?) ?? 0).compareTo((b['id'] as num?) ?? 0);
}

/// Combats retenus par les filtres, triés par date puis id : test et défis exclus, type exact (null : solo, fermier et
/// équipe), jours civils de Paris à partir de `depuis` (null = tout), poireau, `parmi`, version.
List<Map<String, dynamic>> filtrer(
  Iterable<Map<String, dynamic>> all, {
  required int? type,
  String? depuis,
  String? leek,
  Set<String>? parmi,
  String? version,
}) {
  final out = all.where((f) {
    if (!compteEnStats(f)) return false;
    if (type == null
        ? !typesCombat.containsKey(f['type'])
        : f['type'] != type) {
      return false;
    }
    final d = f['date'];
    if (depuis != null && (d is! num || jourParis(d).compareTo(depuis) < 0)) {
      return false;
    }
    if (version != null && cleVersion(f) != version) return false;
    if (leek != null) return nomsDe(f).contains(leek);
    return parmi == null || nomsDe(f).any(parmi.contains);
  }).toList();
  out.sort(_parDateId);
  return out;
}

/// Clé de version (`versionKey` du serveur) : le numéro de logique (`v46`, builds compris), sinon le commit.
String cleVersion(Map f) {
  final v = f['aiVersion'] as Map?;
  final n = v?['number'];
  if (n is int) return 'v$n';
  final c = v?['commit'];
  return c is String ? c : versionInconnue;
}

/// Les `max` plus récentes (premier combat le plus tardif) d'abord ; à date égale, la dernière apparue.
List<T> _plusRecentes<T>(Iterable<T> list, num Function(T) debut, int max) {
  final l = list.indexed.toList()
    ..sort((a, b) {
      final d = debut(b.$2).compareTo(debut(a.$2));
      return d != 0 ? d : b.$1.compareTo(a.$1);
    });
  return [for (final (_, v) in l.take(max)) v];
}

List<VersionPresente> versionsPresentes(Iterable<Map> fights) {
  final n = <String, int>{};
  final debut = <String, num>{};
  final libelle = <String, String>{};
  for (final f in fights) {
    final v = cleVersion(f);
    if (v == versionInconnue) continue;
    n[v] = (n[v] ?? 0) + 1;
    final d = (f['date'] as num?) ?? 0;
    if (d < (debut[v] ?? double.infinity)) debut[v] = d;
    libelle.putIfAbsent(v, () => libelleVersion(f['aiVersion'] as Map?));
  }
  final cles = _plusRecentes(n.keys, (v) => debut[v]!, n.length);
  return [for (final v in cles) (cle: v, libelle: libelle[v]!, n: n[v]!)];
}

List<String> poireauxParCombats(Iterable<Map> fights, {Set<String>? parmi}) {
  final c = <String, int>{};
  for (final f in fights) {
    for (final n in nomsDe(f).toSet()) {
      if (parmi != null && !parmi.contains(n)) continue;
      c[n] = (c[n] ?? 0) + 1;
    }
  }
  return c.keys.toList()..sort((a, b) {
    final d = c[b]!.compareTo(c[a]!);
    return d != 0 ? d : a.compareTo(b);
  });
}

Serie ecartGlissant(
  List<Map> fights,
  String leek, {
  int fenetre = seuilIndice,
  int maxPoints = 300,
}) {
  final pts = <(double, double)>[];
  for (final f in fights) {
    if (!nomsDe(f).contains(leek)) continue;
    final e = fightExpected(f), d = dateDe(f), s = scoreOf(f['result']);
    if (e == null || d == null || s == null) continue;
    pts.add((jourDe(d), (s - e) * 100));
  }
  final out = <Point>[];
  var sum = 0.0;
  for (var i = 0; i < pts.length; i++) {
    sum += pts[i].$2;
    if (i >= fenetre) sum -= pts[i - fenetre].$2;
    final w = min(i + 1, fenetre);
    if (pts.length >= fenetre && w < fenetre) continue;
    out.add(Point(pts[i].$1, sum / w));
  }
  return Serie(leek, echantillonner(out, maxPoints), pts.length);
}

List<(String, double)> debutsVersions(List<Map> fights) {
  final seen = <String>{};
  final out = <(String, double)>[];
  for (final f in fights) {
    final v = cleVersion(f);
    final d = dateDe(f);
    if (v == versionInconnue || d == null || !seen.add(v)) continue;
    out.add((libelleCourtVersion(f['aiVersion'] as Map?), jourDe(d)));
  }
  return out;
}

/// Un point par jour civil de Paris (le dernier du jour) ; l'app d'avant prenait le jour du téléphone.
Serie evolution(List<Map> fights, String leek, String champ) {
  final parJour = <String, Point>{};
  var n = 0;
  for (final f in fights) {
    final v = notrePoireau(f, leek)?[champ];
    final d = dateDe(f);
    if (v is! num || d == null) continue;
    n++;
    parJour[jourParis(f['date'] as num)] = Point(jourDe(d), v.toDouble());
  }
  final pts = parJour.values.toList()..sort((a, b) => a.x.compareTo(b.x));
  return Serie(leek, echantillonner(pts, 300), n);
}

List<BilanVersion> bilanVersions(List<Map> fights, {int max = 10}) {
  final by = <String, BilanVersion>{};
  for (final f in fights) {
    final v = cleVersion(f);
    if (v == versionInconnue) continue;
    by
        .putIfAbsent(
          v,
          () =>
              BilanVersion(v, f['aiVersion'] as Map, (f['date'] as num?) ?? 0),
        )
        .agg
        .add(f['result'] as String?, fightExpected(f));
  }
  return _plusRecentes(by.values, (b) => b.debut, max);
}

List<Agg> tranchesTalent(List<Map> fights) {
  final out = List.generate(tranchesLibelles.length, (_) => Agg());
  for (final f in fights) {
    final g = ecartTalent(f);
    if (g == null) continue;
    out[trancheDe(g)].add(f['result'] as String?, fightExpected(f));
  }
  return out;
}

int? premiereMort(Map f) {
  final turns = (((f['indicators'] as Map?)?['leeks'] as List?) ?? const [])
      .map((l) => (l as Map)['deathTurn'])
      .whereType<num>()
      .map((t) => t.toInt());
  return turns.isEmpty ? null : turns.reduce(min);
}

Defaites partsDefaites(List<Map> fights) {
  final d = Defaites();
  for (final f in fights) {
    if (f['result'] != 'loss') continue;
    d.total++;
    final ind = f['indicators'] as Map?;
    final enemy = ind?['enemyLifePct'];
    final death = premiereMort(f);
    if (ind?['turnLimit'] == true && enemy is num) {
      enemy >= 50 ? d.limiteLoin++ : d.limitePresque++;
    } else if (ind?['turnLimit'] != true && death != null) {
      death <= 5 ? d.mortTot++ : d.mortTard++;
    } else {
      d.sansIndicateurs++;
    }
  }
  return d;
}

/// Même règle que `needsReport` (serveur) : cas partagés dans `functions/test/fixtures/report-todo.json`.
bool journalAAnalyser(Map f) =>
    f['fightReportUnavailable'] == null &&
    (f['fightReport'] as Map?)?['version'] != versionRapport;

List<int> combatsAAnalyser(List<Map> fights) {
  final todo = [
    for (final f in fights)
      if (f['id'] is int && journalAAnalyser(f)) f,
  ]..sort((a, b) => _parDateId(b, a));
  return [for (final f in todo) f['id'] as int];
}

typedef Coupures = ({int ecourtees, int jeu, int nonDistinguees});

/// Même règle que `cutCounts` (serveur) : cas partagés dans `functions/test/fixtures/stats-questions.json`.
Coupures? coupuresDe(Map f, [String? leek]) {
  final r = f['fightReport'] as Map?;
  if (r == null) return null;
  List<Map> of(String k) => [
    for (final e in ((r[k] as List?) ?? const []).cast<Map>())
      if (leek == null ||
          '${e['who']}' == leek ||
          '${e['who']}'.endsWith('(bulbe de $leek)'))
        e,
  ];
  int count(List<Map> l) =>
      l.fold(0, (a, e) => a + ((e['count'] as num?)?.toInt() ?? 1));
  if (r['gameCuts'] is List) {
    return (
      ecourtees: count(of('searchCuts')),
      jeu: of('gameCuts').length,
      nonDistinguees: 0,
    );
  }
  return (
    ecourtees: 0,
    jeu: 0,
    nonDistinguees: count([...of('cuts'), ...of('interruptions')]),
  );
}

List<Gaspillage> gaspillageParVersion(
  List<Map> fights, {
  String? leek,
  int max = 10,
}) {
  final by = <String, Gaspillage>{};
  for (final f in fights) {
    final v = cleVersion(f);
    if (v == versionInconnue) continue;
    final g = by.putIfAbsent(
      v,
      () => Gaspillage(v, f['aiVersion'] as Map, (f['date'] as num?) ?? 0),
    );
    g.combats++;
    final ind = f['indicators'] as Map?;
    for (final l in ((ind?['leeks'] as List?) ?? const []).cast<Map>()) {
      if (leek != null && l['name'] != leek) continue;
      final under = l['tpUnder'];
      final turns = l['turns'] ?? ind?['turns'];
      if (under is! num || turns is! num || turns <= 0) continue;
      g.tours += turns.toInt();
      g.toursSous += under.toInt();
    }
    final c = coupuresDe(f, leek);
    if (c != null) {
      g.analyses++;
      g.ecourtees += c.ecourtees;
      g.jeu += c.jeu;
      g.nonDistinguees += c.nonDistinguees;
    }
  }
  return _plusRecentes(by.values, (g) => g.debut, max);
}

Set<String> _equipementDe(Map? us) {
  final e = us?['equipment'] as Map?;
  if (e == null) return {};
  return {
    for (final w in (e['weapons'] as List?) ?? const []) 'weapon_$w',
    for (final c in (e['chips'] as List?) ?? const []) 'chip_$c',
  };
}

UsageEquipement usageEquipement(List<Map> fights, String leek) {
  final out = UsageEquipement();
  final by = <String, UsageItem>{};
  Set<String> dernier = {};
  for (final f in fights) {
    final l = indicateursPoireau(f, leek);
    final turns = l?['turns'] ?? (f['indicators'] as Map?)?['turns'];
    if (l == null || turns is! num) continue;
    out.combats++;
    out.tours += turns.toInt();
    final equipe = _equipementDe(notrePoireau(f, leek));
    if (equipe.isNotEmpty) dernier = equipe;
    final uses = ((l['uses'] as Map?) ?? const {}).cast<String, Object?>();
    for (final k in {...equipe, ...uses.keys}) {
      final it = by.putIfAbsent(k, () => UsageItem(k));
      it.tours += turns.toInt();
      it.uses += (uses[k] as num?)?.toInt() ?? 0;
    }
  }
  for (final it in by.values) {
    it.equipe = dernier.contains(it.key);
  }
  out.items.addAll(
    by.values.where((it) => dernier.isEmpty || it.equipe).toList()
      ..sort((a, b) {
        final d = b.parTour.compareTo(a.parTour);
        return d != 0 ? d : a.key.compareTo(b.key);
      }),
  );
  return out;
}

double _r1(double v) => (v * 10).round() / 10;
String _jourIso(double x) =>
    DateTime.fromMillisecondsSinceEpoch((x * 86400000).round())
        .toIso8601String()
        .substring(0, 10);

Map<String, Object?> resumePourClaude({
  required List<Map> fights,
  required String? leek,
  Set<String>? parmi,
  required int? type,
  required int? jours,
  required String Function(String key) nomItem,
}) {
  final leeks = leek == null
      ? poireauxParCombats(fights, parmi: parmi).take(4).toList()
      : [leek];
  final versions = bilanVersions(fights);
  final def = partsDefaites(fights);
  final eq = leek == null ? null : usageEquipement(fights, leek);
  return {
    'filtres': {
      'poireau': leek ?? 'tous',
      'type': libelleType(type),
      'periode': jours == null ? 'tout' : '$jours jours',
    },
    'combats': fights.length,
    'progression': [
      for (final l in leeks)
        () {
          final s = ecartGlissant(fights, l);
          return {
            'poireau': l,
            'n': s.n,
            'ecartGlissantPts': [
              for (final p in echantillonner(s.points, 12))
                [_jourIso(p.x), _r1(p.y)],
            ],
          };
        }(),
    ],
    'debutsVersions': [
      for (final (v, x) in debutsVersions(fights).reversed.take(10))
        {'version': v, 'date': _jourIso(x)},
    ],
    'talent': [
      for (final l in leeks)
        () {
          final t = evolution(fights, l, 'talent').points;
          final n = evolution(fights, l, 'level').points;
          return {
            'poireau': l,
            if (t.isNotEmpty) 'talent': [t.first.y.round(), t.last.y.round()],
            if (n.isNotEmpty) 'niveau': [n.first.y.round(), n.last.y.round()],
          };
        }(),
    ],
    'versions': [
      for (final v in versions)
        {
          'version': v.number ?? v.cle,
          'n': v.agg.n,
          'VND': [v.agg.wins, v.agg.draws, v.agg.losses],
          if (v.agg.delta != null) 'ecartPts': _r1(v.agg.delta! * 100),
          if (v.agg.ic95 != null) 'ic95Pts': _r1(v.agg.ic95! * 100),
        },
    ],
    'tranchesTalent': [
      for (final (i, a) in tranchesTalent(fights).indexed)
        if (a.n > 0)
          {
            'ecartTalent': tranchesLibelles[i],
            'n': a.n,
            'reelPct': _r1(a.score! * 100),
            'attenduPct': _r1(a.expected! * 100),
          },
    ],
    'defaites': {
      'n': def.total,
      'mortAvantTour6': def.mortTot,
      'mortPlusTard': def.mortTard,
      'limiteToursAdversaireAuMoins50Pct': def.limiteLoin,
      'limiteToursAdversaireSous50Pct': def.limitePresque,
      'sansIndicateurs': def.sansIndicateurs,
    },
    'gaspillage': [
      for (final g in gaspillageParVersion(fights, leek: leek))
        {
          'version': g.number ?? g.cle,
          'n': g.combats,
          if (g.partSous != null) 'toursSousPtMaxPct': _r1(g.partSous! * 100),
          'combatsAnalyses': g.analyses,
          'recherchesEcourtees': g.ecourtees,
          'coupuresDuJeu': g.jeu,
          if (g.nonDistinguees > 0) 'coupuresNonDistinguees': g.nonDistinguees,
        },
    ],
    if (eq != null)
      'equipement': {
        'poireau': leek,
        'n': eq.combats,
        'tours': eq.tours,
        'items': [
          for (final it in eq.items.take(20))
            {
              'item': nomItem(it.key),
              'usagesParTour': (it.parTour * 100).round() / 100,
              'equipe': it.equipe,
            },
        ],
      },
  };
}

String _nombre(double v) {
  final r = _r1(v);
  return r == r.roundToDouble() ? '${r.round()}' : '$r'.replaceAll('.', ',');
}

List<String> questionsSuggerees({
  required List<Map> fights,
  required String? leek,
  required Map<String, dynamic> catalog,
  required Map? stats,
  required String Function(String key) nomItem,
}) {
  final out = <String>[];
  if (leek != null) {
    final eq = usageEquipement(fights, leek);
    final top = eq.items.where((i) => i.uses > 0).firstOrNull;
    if (top != null) {
      final pct = pctDuMax(
        top.parTour,
        maxParTour(catalog[top.key] as Map?, stats?['tp']),
      );
      out.add(
        pct == null
            ? '${nomItem(top.key)} : ${_nombre(top.parTour)} usage par tour, est-ce bien ?'
            : '${nomItem(top.key)} : $pct % de son maximum, est-ce bien ?',
      );
    }
  }
  final versions = bilanVersions(fights);
  if (versions.isNotEmpty && versions.first.agg.delta != null) {
    final v = versions.first;
    final d = v.agg.delta! * 100;
    final avant = versions.length > 1 ? versions[1] : null;
    if (avant?.agg.delta != null && v.agg.delta! < avant!.agg.delta!) {
      out.add(
        'La ${v.libelle} fait ${_nombre(d)} pts contre ${_nombre(avant.agg.delta! * 100)} pour la '
        '${avant.libelle} : pourquoi ?',
      );
    } else if (avant == null && d < 0) {
      out.add('La ${v.libelle} est à ${_nombre(d)} pts du talent : pourquoi ?');
    }
  }
  final def = partsDefaites(fights);
  if (def.classees > 0) {
    final causes = [
      (def.mortTot, 'mort au tour 5 ou avant'),
      (def.mortTard, 'mort plus tard'),
      (def.limiteLoin, 'limite de tours loin de gagner'),
      (def.limitePresque, 'limite de tours presque gagné'),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    final (n, cause) = causes.first;
    out.add(
      'Je perds surtout par $cause (${(100 * n / def.classees).round()} %) : que changer ?',
    );
  }
  return out.take(3).toList();
}
