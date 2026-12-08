import 'dart:math';

/// Calculs de l'écran Statistiques (tableau de bord en cartes). Fonctions pures, testées par `test/stats_test.dart`.
/// Un combat est la carte Firestore de `fights` : date (secondes Unix), type, context, result, us/them,
/// aiVersion, indicators, fightReport (résumé du rapport ; le rapport complet est dans `fightReports/{id}`).

/// Nombre de combats sous lequel un groupe n'est qu'un indice.
const seuilIndice = 20;

/// Score attendu (formule de type Elo sur le talent moyen de chaque camp) : probabilité de victoire attendue.
double expectedScore(num usTalent, num themTalent) =>
    1 / (1 + pow(10, (themTalent - usTalent) / 400));

/// Score réel d'un combat : victoire 1, nul 0,5, défaite 0.
double scoreOf(Object? result) => switch (result) {
  'win' => 1.0,
  'draw' => 0.5,
  _ => 0.0,
};

/// Agrégat d'un groupe de combats.
class Agg {
  int n = 0, wins = 0, draws = 0, losses = 0;
  double _score = 0, _expected = 0, _sq = 0;
  int _weighted = 0; // combats où les deux talents sont connus

  void add(String? result, double? expected) {
    n++;
    final s = scoreOf(result);
    if (result == 'win') wins++;
    if (result == 'draw') draws++;
    if (result == 'loss') losses++;
    if (expected != null) {
      _weighted++;
      _score += s;
      _expected += expected;
      _sq += (s - expected) * (s - expected);
    }
  }

  double get winRate => n == 0 ? 0 : wins / n;

  /// Score réel moyen (nul = ½) sur les combats où les deux talents sont connus.
  double? get score => _weighted == 0 ? null : _score / _weighted;

  /// Score réel moins score attendu, moyen par combat : > 0 = mieux que ce que l'écart de talent prédit.
  double? get delta => _weighted == 0 ? null : (_score - _expected) / _weighted;
  double? get expected => _weighted == 0 ? null : _expected / _weighted;

  /// Demi-largeur de l'intervalle à 95 % de [delta] : erreur standard × 1,96 (null sous 2 combats pondérés).
  double? get ic95 {
    if (_weighted < 2) return null;
    final m = (_score - _expected) / _weighted;
    final variance = max(0.0, (_sq - _weighted * m * m) / (_weighted - 1));
    return 1.96 * sqrt(variance / _weighted);
  }

  bool get indice => n < seuilIndice;
}

double? _avgTalent(List? side) {
  final t = (side ?? [])
      .map((x) => (x as Map)['talent'])
      .whereType<num>()
      .toList();
  return t.isEmpty ? null : t.reduce((a, b) => a + b) / t.length;
}

double? fightExpected(Map f) {
  final us = _avgTalent(f['us'] as List?),
      them = _avgTalent(f['them'] as List?);
  return us == null || them == null ? null : expectedScore(us, them);
}

/// Écart de talent moyen d'un combat : nous − eux.
double? ecartTalent(Map f) {
  final us = _avgTalent(f['us'] as List?),
      them = _avgTalent(f['them'] as List?);
  return us == null || them == null ? null : us - them;
}

/// Date d'un combat (champ `date`, secondes Unix).
DateTime? dateDe(Map f) {
  final d = f['date'];
  return d is num
      ? DateTime.fromMillisecondsSinceEpoch(d.toInt() * 1000)
      : null;
}

/// Abscisse des graphiques temporels : jours depuis l'origine Unix.
double jourDe(DateTime d) => d.millisecondsSinceEpoch / 86400000;

/// Noms de nos poireaux dans un combat.
List<String> nomsDe(Map f) => [
  for (final x in (f['us'] as List?) ?? const [])
    if ((x as Map)['name'] is String) x['name'] as String,
];

/// Entrée d'un de nos poireaux dans `us`, par son nom.
Map? notrePoireau(Map f, String leek) => ((f['us'] as List?) ?? const [])
    .cast<Map>()
    .where((x) => x['name'] == leek)
    .firstOrNull;

/// Indicateurs d'un de nos poireaux, par son nom exact (null s'il n'en a pas).
Map? indicateursPoireau(Map f, String leek) =>
    (((f['indicators'] as Map?)?['leeks'] as List?) ?? const [])
        .cast<Map>()
        .where((l) => l['name'] == leek)
        .firstOrNull;

/// Types de combat de l'écran (type Leek Wars) : la battle royale (3) n'y figure pas.
const typesCombat = {0: 'solo', 1: 'fermier', 2: 'équipe'};

/// Combats retenus par les filtres, triés par date croissante : combats de test (context 0) exclus,
/// type exact, `jours` derniers jours (null = tout), poireau présent dans notre camp (null = tous), version d'IA
/// (`aiVersion.number`, null = toutes).
List<Map<String, dynamic>> filtrer(
  Iterable<Map<String, dynamic>> all, {
  required int type,
  int? jours,
  String? leek,
  Set<String>? parmi,
  int? version,
  required DateTime now,
}) {
  final depuis = jours == null ? null : now.subtract(Duration(days: jours));
  final out = all.where((f) {
    if (f['context'] == 0 || f['type'] != type) return false;
    final d = dateDe(f);
    if (depuis != null && (d == null || d.isBefore(depuis))) return false;
    if (version != null && numeroVersion(f) != version) return false;
    if (leek != null) return nomsDe(f).contains(leek);
    return parmi == null || nomsDe(f).any(parmi.contains);
  }).toList();
  out.sort(
    (a, b) => ((a['date'] as num?) ?? 0).compareTo((b['date'] as num?) ?? 0),
  );
  return out;
}

/// Numéro lisible de la version d'IA d'un combat (`aiVersion.number`), null si inconnu.
int? numeroVersion(Map f) =>
    ((f['aiVersion'] as Map?)?['number'] as num?)?.toInt();

/// Versions présentes dans `fights`, de la plus récente à la plus ancienne, avec leur nombre de combats.
List<(int, int)> versionsPresentes(Iterable<Map> fights) {
  final n = <int, int>{};
  for (final f in fights) {
    final v = numeroVersion(f);
    if (v != null) n[v] = (n[v] ?? 0) + 1;
  }
  return [for (final v in n.keys.toList()..sort((a, b) => b - a)) (v, n[v]!)];
}

/// Un de nos comptes et ses poireaux (noms triés).
class Compte {
  Compte(this.id, this.nom, this.poireaux);
  final int id;
  final String nom;
  final List<String> poireaux;
}

/// Nos comptes (`accounts`) avec leurs poireaux (`leeks`, par `farmerId`), par nom de compte. Un compte sans poireau
/// est omis.
List<Compte> comptesDe(Iterable<Map> accounts, Iterable<Map> leeks) {
  final out = <Compte>[];
  for (final a in accounts) {
    final id = (a['farmerId'] as num?)?.toInt();
    if (id == null) continue;
    final noms = [
      for (final l in leeks)
        if ((l['farmerId'] as num?)?.toInt() == id && l['name'] is String)
          l['name'] as String,
    ]..sort();
    if (noms.isNotEmpty) out.add(Compte(id, '${a['name'] ?? id}', noms));
  }
  return out..sort((a, b) => a.nom.compareTo(b.nom));
}

/// Phrase de l'état vide quand les filtres ne laissent aucun combat.
String messageFiltreVide({required int type, int? jours, String? leek}) {
  final de = leek == null ? '' : ' de $leek';
  final periode = jours == null ? '' : ' sur $jours jours';
  final fin = jours == null ? '' : ' Élargis la période.';
  return 'Aucun combat ${typesCombat[type]}$de$periode.$fin';
}

/// Nos poireaux par nombre de combats, du plus joué au moins joué (à égalité, par nom). `parmi` : seuls ces
/// poireaux comptent (les coéquipiers d'autres fermiers sont aussi dans `us`).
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

/// Point d'un graphique : abscisse en jours (voir [jourDe]), ordonnée.
class Point {
  const Point(this.x, this.y);
  final double x, y;
  @override
  String toString() => '($x, $y)';
}

/// Garde `max` éléments au plus, répartis régulièrement, le dernier toujours compris.
List<T> echantillonner<T>(List<T> list, int max) {
  if (list.length <= max || max < 2) return list;
  final step = (list.length - 1) / (max - 1);
  return [for (var i = 0; i < max; i++) list[(i * step).round()]];
}

/// Série d'un poireau : points tracés et nombre de combats utilisés.
class Serie {
  const Serie(this.leek, this.points, this.n);
  final String leek;
  final List<Point> points;
  final int n;
}

/// Carte 1 : écart (score réel − attendu, en points de %) en moyenne glissante sur `fenetre` combats, triés par date.
/// Les combats sans talent connu sont ignorés. Avec au moins `fenetre` combats, la courbe commence au premier point
/// où la fenêtre est pleine ; en dessous, c'est la moyenne cumulée (un indice).
Serie ecartGlissant(
  List<Map> fights,
  String leek, {
  int fenetre = seuilIndice,
  int maxPoints = 300,
}) {
  final pts = <(double, double)>[];
  for (final f in fights) {
    if (!nomsDe(f).contains(leek)) continue;
    final e = fightExpected(f), d = dateDe(f);
    if (e == null || d == null) continue;
    pts.add((jourDe(d), (scoreOf(f['result']) - e) * 100));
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

/// Premier combat de chaque version d'IA (`aiVersion.number`) : abscisse et numéro, par date croissante.
List<(int, double)> debutsVersions(List<Map> fights) {
  final seen = <int>{};
  final out = <(int, double)>[];
  for (final f in fights) {
    final n = (f['aiVersion'] as Map?)?['number'];
    final d = dateDe(f);
    if (n is! num || d == null || !seen.add(n.toInt())) continue;
    out.add((n.toInt(), jourDe(d)));
  }
  return out;
}

/// Carte 2 : talent (`champ` = 'talent') ou niveau ('level') d'un poireau avant chaque combat, un point par jour
/// (le dernier du jour).
Serie evolution(List<Map> fights, String leek, String champ) {
  final parJour = <int, Point>{};
  var n = 0;
  for (final f in fights) {
    final v = notrePoireau(f, leek)?[champ];
    final d = dateDe(f);
    if (v is! num || d == null) continue;
    n++;
    parJour[DateTime(d.year, d.month, d.day).millisecondsSinceEpoch] = Point(
      jourDe(d),
      v.toDouble(),
    );
  }
  final pts = parJour.values.toList()..sort((a, b) => a.x.compareTo(b.x));
  return Serie(leek, echantillonner(pts, 300), n);
}

/// Bilan d'une version d'IA.
class BilanVersion {
  BilanVersion(this.number, this.aiVersion);
  final int number;

  /// `aiVersion` du premier combat de la version : libellé par `versionIa`.
  final Map aiVersion;
  final agg = Agg();
}

/// Carte 3 : V/N/D et écart au talent par version (`aiVersion.number`), les `max` plus récentes, la plus récente
/// d'abord. La version inconnue est exclue.
List<BilanVersion> bilanVersions(List<Map> fights, {int max = 10}) {
  final by = <int, BilanVersion>{};
  for (final f in fights) {
    final v = f['aiVersion'] as Map?;
    final n = v?['number'];
    if (n is! num) continue;
    by
        .putIfAbsent(n.toInt(), () => BilanVersion(n.toInt(), v!))
        .agg
        .add(f['result'] as String?, fightExpected(f));
  }
  final list = by.values.toList()..sort((a, b) => b.number.compareTo(a.number));
  return list.take(max).toList();
}

/// Tranches d'écart de talent moyen (nous − eux), dans l'ordre d'affichage.
const tranchesLibelles = [
  '≤ -200',
  '-200 à -100',
  '-100 à -50',
  '-50 à +50',
  '+50 à +100',
  '+100 à +200',
  '≥ +200',
];

/// Même tranches dites du point de vue de l'adversaire (« -200 » : il a 200 de talent de plus que toi).
const tranchesAdversaire = [
  'bien plus fort',
  'plus fort',
  'un peu plus fort',
  'à égalité',
  'un peu plus faible',
  'plus faible',
  'bien plus faible',
];

/// Indice de la tranche d'un écart de talent dans [tranchesLibelles].
int trancheDe(double gap) {
  if (gap <= -200) return 0;
  if (gap <= -100) return 1;
  if (gap < -50) return 2;
  if (gap <= 50) return 3;
  if (gap < 100) return 4;
  if (gap < 200) return 5;
  return 6;
}

/// Carte 4 : un agrégat par tranche de [tranchesLibelles] (score réel et attendu par `Agg.score` et
/// `Agg.expected`). Les combats sans talent connu sont ignorés.
List<Agg> tranchesTalent(List<Map> fights) {
  final out = List.generate(tranchesLibelles.length, (_) => Agg());
  for (final f in fights) {
    final g = ecartTalent(f);
    if (g == null) continue;
    out[trancheDe(g)].add(f['result'] as String?, fightExpected(f));
  }
  return out;
}

/// Carte 5 : défaites rangées en quatre parts.
class Defaites {
  int total = 0;

  /// Premier de nos poireaux mort au tour 5 ou avant.
  int mortTot = 0;

  /// Premier de nos poireaux mort après le tour 5.
  int mortTard = 0;

  /// Limite de tours, adversaire le plus entamé à 50 % de vie ou plus.
  int limiteLoin = 0;

  /// Limite de tours, adversaire sous 50 % de vie : presque gagné.
  int limitePresque = 0;

  /// Défaites sans indicateurs (ou sans tour de mort ni limite de tours).
  int sansIndicateurs = 0;

  int get classees => mortTot + mortTard + limiteLoin + limitePresque;
}

/// Tour de mort du premier de nos poireaux mort (null si aucun n'est mort ou sans indicateurs).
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

/// Version courante du rapport de combat (`REPORT_VERSION`, `functions/src/fightReport.ts`). Un changement se fait des
/// deux côtés : `functions/test/fixtures/report-todo.json` le vérifie.
const versionRapport = 3;

/// Le journal du combat reste à analyser avant « Décrypter avec Claude » : pas de rapport à la version courante, et
/// journal pas marqué indisponible sur Leek Wars. Même règle que `needsReport` (serveur, `functions/src/reportBatch.ts`) :
/// cas partagés dans `functions/test/fixtures/report-todo.json`.
bool journalAAnalyser(Map f) =>
    f['fightReportUnavailable'] == null &&
    (f['fightReport'] as Map?)?['version'] != versionRapport;

/// Ids des combats dont le journal reste à analyser, du plus récent au plus ancien.
List<int> combatsAAnalyser(List<Map> fights) {
  final todo =
      [
        for (final f in fights)
          if (f['id'] is int && journalAAnalyser(f)) f,
      ]..sort(
        (a, b) =>
            ((b['date'] as num?) ?? 0).compareTo((a['date'] as num?) ?? 0),
      );
  return [for (final f in todo) f['id'] as int];
}

/// Carte 6 : tours joués sous les PT max, recherches écourtées et coupures du jeu, pour une version.
class Gaspillage {
  Gaspillage(this.number);
  final int number;
  int tours = 0, toursSous = 0, combats = 0;

  /// Combats dont le journal a été analysé (`fightReport`) et leurs coupures, en deux sortes (`Coupures`).
  int analyses = 0, ecourtees = 0, jeu = 0, nonDistinguees = 0;

  double? get partSous => tours == 0 ? null : toursSous / tours;
}

/// Coupures d'un combat : recherches écourtées (l'IA arrête sa recherche pour tenir son budget, normal), coupures du jeu
/// (tour perdu, module rechargé) et, pour un rapport d'avant la distinction, son ancien total non distingué.
typedef Coupures = ({int ecourtees, int jeu, int nonDistinguees});

/// Coupures d'un combat (`fightReport.searchCuts`, compté `count` fois, et `gameCuts`, une par tour perdu), restreintes
/// à un poireau et ses bulbes si `leek` est donné. Ancien rapport (`cuts` et `interruptions`) : total dans
/// `nonDistinguees`. Null si le journal n'a pas été analysé. Même règle que `cutCounts` (serveur, `functions/src/cuts.ts`) :
/// cas partagés dans `functions/test/fixtures/stats-questions.json`.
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

/// Carte 6 par version (la plus récente d'abord, `max` au plus) : nos poireaux, ou seulement `leek`.
List<Gaspillage> gaspillageParVersion(
  List<Map> fights, {
  String? leek,
  int max = 10,
}) {
  final by = <int, Gaspillage>{};
  for (final f in fights) {
    final n = (f['aiVersion'] as Map?)?['number'];
    if (n is! num) continue;
    final g = by.putIfAbsent(n.toInt(), () => Gaspillage(n.toInt()));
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
  final list = by.values.toList()..sort((a, b) => b.number.compareTo(a.number));
  return list.take(max).toList();
}

/// Usage d'un item par un poireau.
class UsageItem {
  UsageItem(this.key);

  /// Clé du catalogue (`weapon_<id>`, `chip_<id>`, ou `chip_t<template>` si le catalogue l'ignore).
  final String key;
  int uses = 0;

  /// Tours joués dans les combats où l'item était équipé (ou utilisé, si l'équipement du combat manque).
  int tours = 0;

  /// Équipé lors du combat le plus récent.
  bool equipe = false;

  double get parTour => tours == 0 ? 0 : uses / tours;
}

/// Carte 7 : usage par tour des items d'un poireau.
class UsageEquipement {
  int combats = 0, tours = 0;
  final items = <UsageItem>[];
}

Set<String> _equipementDe(Map? us) {
  final e = us?['equipment'] as Map?;
  if (e == null) return {};
  return {
    for (final w in (e['weapons'] as List?) ?? const []) 'weapon_$w',
    for (final c in (e['chips'] as List?) ?? const []) 'chip_$c',
  };
}

/// Items équipés lors du combat le plus récent (avec équipement connu) et items utilisés, triés par usage par tour
/// décroissant. Un item n'est compté que sur les tours des combats où il était équipé.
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
  // Équipement connu : seulement les items portés aujourd'hui ; sinon tous ceux utilisés.
  out.items.addAll(
    by.values.where((it) => dernier.isEmpty || it.equipe).toList()
      ..sort((a, b) => b.parTour.compareTo(a.parTour)),
  );
  return out;
}

double _r1(double v) => (v * 10).round() / 10;
String _jourIso(double x) =>
    DateTime.fromMillisecondsSinceEpoch((x * 86400000).round())
        .toIso8601String()
        .substring(0, 10);

/// Résumé compact des séries des cartes, envoyé à Claude par « Décrypter avec Claude ». Aucune donnée personnelle
/// hormis les noms de poireaux ; chaque groupe porte son nombre de combats `n`. `nomItem` : nom lisible d'un item.
Map<String, Object?> resumePourClaude({
  required List<Map> fights,
  required String? leek,
  Set<String>? parmi,
  required int type,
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
      'type': typesCombat[type],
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
          'version': v.number,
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
          'version': g.number,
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

/// Constat de Claude sur les statistiques (sortie structurée d'`explainStats`).
class Constat {
  const Constat({
    required this.texte,
    required this.chiffre,
    required this.confiance,
    required this.action,
    required this.cible,
  });
  final String texte, chiffre, action;

  /// `forte`, `moyenne` ou `indice`.
  final String confiance;

  /// `equipement`, `versions` ou `aucune`.
  final String cible;
}

/// Constats d'un décryptage rangé dans `analyses` (3 au plus). Null pour un ancien décryptage (texte Markdown,
/// sans `constats`) ou un document illisible : l'écran demande de le relancer.
List<Constat>? constatsDe(Map? doc) {
  final list = doc?['constats'];
  if (list is! List) return null;
  return [
    for (final c in list.whereType<Map>().take(3))
      Constat(
        texte: '${c['texte'] ?? ''}',
        chiffre: '${c['chiffre'] ?? ''}',
        confiance: const ['forte', 'moyenne', 'indice'].contains(c['confiance'])
            ? c['confiance'] as String
            : 'indice',
        action: '${c['action'] ?? ''}',
        cible: const ['equipement', 'versions'].contains(c['cible'])
            ? c['cible'] as String
            : 'aucune',
      ),
  ];
}
