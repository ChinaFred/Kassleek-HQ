import 'dart:math';

import 'stats_jours.dart';

/// Calculs de l'écran Statistiques (tableau de bord en cartes). Fonctions pures sur les groupes des documents du jour
/// (`statsJours`, lus par `stats_jours.dart`), testées par `test/stats_jours_test.dart` : elles donnent les mêmes
/// résultats que l'ancien calcul sur la liste des combats, gardé comme référence dans `test/stats_reference.dart`.

/// Nombre de combats sous lequel un groupe n'est qu'un indice.
const seuilIndice = 20;

/// Score réel d'un combat : victoire 1, nul 0,5, défaite 0 ; null pour un résultat inconnu (camp non identifié).
double? scoreOf(Object? result) => switch (result) {
  'win' => 1.0,
  'draw' => 0.5,
  'loss' => 0.0,
  _ => null,
};

/// Agrégat d'un groupe de combats. Même décompte que `tally` (serveur, `functions/src/fightSet.ts`) : cas partagés dans
/// `functions/test/fixtures/tally-cases.json`. Un résultat inconnu est compté à part (`unknown`), hors de tout le reste ;
/// l'écart au talent ne porte que sur les combats dont les deux talents sont connus.
class Agg {
  int wins = 0, draws = 0, losses = 0;

  /// Combats au résultat inconnu : ni victoire, ni nul, ni défaite.
  int unknown = 0;
  double _score = 0, _expected = 0, _variance = 0;
  int _rated = 0; // résultat connu et talents des deux camps connus

  void add(String? result, double? expected) {
    final s = scoreOf(result);
    if (s == null) {
      unknown++;
      return;
    }
    if (s == 1) {
      wins++;
    } else if (s == 0) {
      losses++;
    } else {
      draws++;
    }
    if (expected == null) return;
    _rated++;
    _score += s;
    _expected += expected;
    _variance += expected * (1 - expected);
  }

  /// Ajoute les sommes d'un groupe d'un document du jour (même décompte que [add], fait par le serveur).
  void cumuler(SommesAgg s) {
    wins += s.wins;
    draws += s.draws;
    losses += s.losses;
    unknown += s.unknown;
    _rated += s.rated;
    _score += s.score;
    _expected += s.expected;
    _variance += s.variance;
  }

  /// Combats au résultat connu.
  int get n => wins + draws + losses;

  /// Combats comptés dans l'écart au talent.
  int get rated => _rated;

  /// Sommes sur [rated] : score réel (nul = ½) et score attendu.
  double get scoreTotal => _score;
  double get expectedTotal => _expected;

  double get winRate => n == 0 ? 0 : wins / n;

  /// Score réel moyen (nul = ½) sur les combats où les deux talents sont connus.
  double? get score => _rated == 0 ? null : _score / _rated;

  /// Score réel moins score attendu, moyen par combat : > 0 = mieux que ce que l'écart de talent prédit.
  double? get delta => _rated == 0 ? null : (_score - _expected) / _rated;
  double? get expected => _rated == 0 ? null : _expected / _rated;

  /// Demi-largeur de l'intervalle à 95 % de [delta] : la marge du serveur (`margin` = 1,96 × √Σ e(1−e), en victoires)
  /// ramenée à un combat. Null sans combat pondéré.
  double? get ic95 => _rated == 0 ? null : 1.96 * sqrt(_variance) / _rated;

  bool get indice => n < seuilIndice;
}

/// Abscisse des graphiques temporels : jours depuis l'origine Unix.
double jourDe(DateTime d) => d.millisecondsSinceEpoch / 86400000;

/// Abscisse d'une date de combat en secondes Unix.
double _x(int date) => jourDe(DateTime.fromMillisecondsSinceEpoch(date * 1000));

/// Types de combat de l'écran (type Leek Wars) : la battle royale (3) n'y figure pas.
const typesCombat = {0: 'solo', 1: 'fermier', 2: 'équipe'};

/// Libellé d'un filtre de type pour Claude et l'écran : « tous » (null), « solo », « fermier », « équipe ».
String libelleType(int? type) => type == null ? 'tous' : typesCombat[type]!;

/// Combat compté dans les statistiques : ni combat de test (contexte 0), ni défi (contexte 1 : talent inchangé, adversaire
/// choisi, rejeux en défi compris). Même règle que `rejectReason` et `counts` du serveur (`functions/src/fightSet.ts`,
/// `statsDays.ts`).
bool compteEnStats(Map f) => f['context'] != 0 && f['context'] != 1;

/// Version inconnue : combat sans commit publié.
const versionInconnue = 'inconnue';

/// Libellé d'une version : « version N » si elle est numérotée, sinon « version » suivi du commit.
String libelleVersion(Map? aiVersion) {
  final n = aiVersion?['number'];
  if (n is num) return 'version ${n.toInt()}';
  final c = aiVersion?['commit'];
  return c is String ? 'version $c' : 'version inconnue';
}

/// Libellé court d'une version sur un graphique : « v23 », sinon le commit.
String libelleCourtVersion(Map? aiVersion) {
  final n = aiVersion?['number'];
  if (n is num) return 'v${n.toInt()}';
  final c = aiVersion?['commit'];
  return c is String ? c : '?';
}

/// Premier groupe (date puis id de son premier combat) de chaque version connue : son début et son `aiVersion`.
Map<String, GroupeStats> _premiers(Iterable<GroupeStats> groupes) {
  final out = <String, GroupeStats>{};
  for (final g in groupes) {
    if (g.version == versionInconnue) continue;
    final p = out[g.version];
    if (p == null || avant(g.premier, g.premierId, p.premier, p.premierId)) {
      out[g.version] = g;
    }
  }
  return out;
}

/// Versions de [premiers], la plus récente (premier combat le plus tardif) d'abord ; à date égale, l'id le plus grand.
List<String> _plusRecentes(Map<String, GroupeStats> premiers) =>
    premiers.keys.toList()..sort((a, b) {
      final x = premiers[a]!, y = premiers[b]!;
      return avant(x.premier, x.premierId, y.premier, y.premierId) ? 1 : -1;
    });

/// Une version présente dans des combats : clé (commit), libellé, nombre de combats.
typedef VersionPresente = ({String cle, String libelle, int n});

/// Versions connues (commit) présentes dans les groupes, de la plus récente (premier combat le plus tardif) à la plus
/// ancienne, avec leur nombre de combats. La version inconnue n'y figure pas.
List<VersionPresente> versionsPresentes(Iterable<GroupeStats> groupes) {
  final n = <String, int>{};
  for (final g in groupes) {
    n[g.version] = (n[g.version] ?? 0) + g.n;
  }
  final premiers = _premiers(groupes);
  return [
    for (final v in _plusRecentes(premiers))
      (cle: v, libelle: libelleVersion(premiers[v]!.aiVersion), n: n[v]!),
  ];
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
String messageFiltreVide({required int? type, int? jours, String? leek}) {
  final de = leek == null ? '' : ' de $leek';
  final periode = jours == null ? '' : ' sur $jours jours';
  final fin = jours == null ? '' : ' Élargis la période.';
  final sorte = type == null ? '' : ' ${typesCombat[type]}';
  return 'Aucun combat$sorte$de$periode.$fin';
}

/// Combats des groupes : chacun n'est que dans un groupe.
int nombreCombats(Iterable<GroupeStats> groupes) =>
    groupes.fold(0, (a, g) => a + g.n);

/// Nos poireaux par nombre de combats, du plus joué au moins joué (à égalité, par nom). `parmi` : seuls ces
/// poireaux comptent (les coéquipiers d'autres fermiers sont aussi dans la composition).
List<String> poireauxParCombats(
  Iterable<GroupeStats> groupes, {
  Set<String>? parmi,
}) {
  final c = <String, int>{};
  for (final g in groupes) {
    for (final n in g.compo) {
      if (parmi != null && !parmi.contains(n)) continue;
      c[n] = (c[n] ?? 0) + g.n;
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

/// Carte 1 : écart (score réel − attendu, en points de %) en moyenne glissante sur `fenetre` combats, triés par date
/// puis id. Les combats sans talent connu ou au résultat inconnu sont ignorés. Avec au moins `fenetre` combats, la
/// courbe commence au premier point où la fenêtre est pleine ; en dessous, c'est la moyenne cumulée (un indice).
Serie ecartGlissant(
  Iterable<GroupeStats> groupes,
  String leek, {
  int fenetre = seuilIndice,
  int maxPoints = 300,
}) {
  final pts = <(int, int, double)>[];
  for (final g in groupes) {
    if (!g.compo.contains(leek)) continue;
    for (var i = 0; i < g.n; i++) {
      final e = g.ecarts[i];
      if (e != null) pts.add((g.dates[i], g.ids[i] ?? 0, e));
    }
  }
  pts.sort((a, b) => avant(a.$1, a.$2, b.$1, b.$2) ? -1 : 1);
  final out = <Point>[];
  var sum = 0.0;
  for (var i = 0; i < pts.length; i++) {
    sum += pts[i].$3;
    if (i >= fenetre) sum -= pts[i - fenetre].$3;
    final w = min(i + 1, fenetre);
    if (pts.length >= fenetre && w < fenetre) continue;
    out.add(Point(_x(pts[i].$1), sum / w));
  }
  return Serie(leek, echantillonner(out, maxPoints), pts.length);
}

/// Premier combat de chaque version d'IA (version inconnue exclue) : libellé court ([libelleCourtVersion]) et
/// abscisse, par date croissante.
List<(String, double)> debutsVersions(Iterable<GroupeStats> groupes) {
  final premiers = _premiers(groupes);
  return [
    for (final v in _plusRecentes(premiers).reversed)
      (libelleCourtVersion(premiers[v]!.aiVersion), _x(premiers[v]!.premier)),
  ];
}

/// Carte 2 : talent (`champ` = 'talent') ou niveau ('level') d'un poireau avant chaque combat, un point par jour civil
/// de Paris (le dernier du jour).
Serie evolution(Iterable<GroupeStats> groupes, String leek, String champ) {
  final parJour = <String, DerniereValeur>{};
  var n = 0;
  for (final g in groupes) {
    final p = g.poireau(leek);
    final v = champ == 'talent' ? p?.talent : p?.niveau;
    if (v == null) continue;
    n += v.n;
    final d = parJour[g.jour];
    if (d == null || avant(d.t, d.id, v.t, v.id)) parJour[g.jour] = v;
  }
  final pts = [for (final v in parJour.values) Point(_x(v.t), v.v)]
    ..sort((a, b) => a.x.compareTo(b.x));
  return Serie(leek, echantillonner(pts, 300), n);
}

/// Bilan d'une version d'IA.
class BilanVersion {
  BilanVersion(this.cle, this.aiVersion, this.debut);

  /// Commit de la version.
  final String cle;

  /// `aiVersion` du premier combat de la version : libellé par `versionIa`.
  final Map aiVersion;

  /// Date du premier combat (secondes Unix) : ordre des versions.
  final num debut;
  final agg = Agg();

  /// Numéro de la version, s'il est connu : un libellé seulement.
  int? get number => (aiVersion['number'] as num?)?.toInt();
  String get libelle => libelleVersion(aiVersion);
}

/// Carte 3 : V/N/D et écart au talent par version (clé : le commit), les `max` plus récentes, la plus récente d'abord.
/// La version inconnue est exclue.
List<BilanVersion> bilanVersions(
  Iterable<GroupeStats> groupes, {
  int max = 10,
}) {
  final premiers = _premiers(groupes);
  final by = {
    for (final v in _plusRecentes(premiers).take(max))
      v: BilanVersion(
        v,
        premiers[v]!.aiVersion ?? const {},
        premiers[v]!.premier,
      ),
  };
  for (final g in groupes) {
    by[g.version]?.agg.cumuler(g.agg);
  }
  return by.values.toList();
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

/// Indice de la tranche d'un écart de talent dans [tranchesLibelles]. Même règle que `trancheOf` (serveur).
int trancheDe(double gap) {
  if (gap <= -200) return 0;
  if (gap <= -100) return 1;
  if (gap < -50) return 2;
  if (gap <= 50) return 3;
  if (gap < 100) return 4;
  if (gap < 200) return 5;
  return 6;
}

/// Une tranche de la carte 4 : combats au résultat connu (talents des deux camps connus), scores réel et attendu.
class Tranche {
  int n = 0;
  double scoreTotal = 0, attenduTotal = 0;

  /// Score réel moyen (nul = ½) et score attendu moyen ; null sans combat.
  double? get score => n == 0 ? null : scoreTotal / n;
  double? get expected => n == 0 ? null : attenduTotal / n;
  bool get indice => n < seuilIndice;
}

/// Carte 4 : une tranche par libellé de [tranchesLibelles]. Les combats sans talent connu sont ignorés.
List<Tranche> tranchesTalent(Iterable<GroupeStats> groupes) {
  final out = List.generate(tranchesLibelles.length, (_) => Tranche());
  for (final g in groupes) {
    for (var i = 0; i < out.length; i++) {
      out[i]
        ..n += g.tranchesN[i]
        ..scoreTotal += g.tranchesScore[i]
        ..attenduTotal += g.tranchesAttendu[i];
    }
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

Defaites partsDefaites(Iterable<GroupeStats> groupes) {
  final d = Defaites();
  for (final g in groupes) {
    final x = g.defaites;
    d
      ..total += x['total']!
      ..mortTot += x['mortTot']!
      ..mortTard += x['mortTard']!
      ..limiteLoin += x['limiteLoin']!
      ..limitePresque += x['limitePresque']!
      ..sansIndicateurs += x['sansIndicateurs']!;
  }
  return d;
}

/// Version courante du rapport de combat (`REPORT_VERSION`, `functions/src/fightReport.ts`). Un changement se fait des
/// deux côtés : `functions/test/fixtures/report-todo.json` le vérifie.
const versionRapport = 4;

/// Ids des combats dont le journal reste à analyser avant « Décrypter avec Claude » (pas de rapport à la version
/// courante, journal pas marqué indisponible sur Leek Wars : règle `needsReport` du serveur), du plus récent au plus
/// ancien (à date égale, l'id le plus grand d'abord).
List<int> combatsAAnalyser(Iterable<GroupeStats> groupes) {
  final todo = <(int, int)>[];
  for (final g in groupes) {
    for (var i = 0; i < g.n; i++) {
      final id = g.ids[i], r = g.rapports[i];
      if (id != null && r >= 0 && r != versionRapport) {
        todo.add((g.dates[i], id));
      }
    }
  }
  todo.sort((a, b) => avant(a.$1, a.$2, b.$1, b.$2) ? 1 : -1);
  return [for (final (_, id) in todo) id];
}

/// Carte 6 : tours joués sous les PT max, recherches écourtées et coupures du jeu, pour une version.
class Gaspillage {
  Gaspillage(this.cle, this.aiVersion, this.debut);

  /// Commit de la version et `aiVersion` de son premier combat.
  final String cle;
  final Map aiVersion;

  /// Date du premier combat (secondes Unix) : ordre des versions.
  final num debut;

  /// Numéro de la version, s'il est connu : un libellé seulement.
  int? get number => (aiVersion['number'] as num?)?.toInt();
  String get libelle => libelleVersion(aiVersion);
  int tours = 0, toursSous = 0, combats = 0;

  /// Combats dont le journal a été analysé (`fightReport`) et leurs coupures : recherches écourtées (l'IA arrête sa
  /// recherche pour tenir son budget, normal), coupures du jeu (tour perdu) et, pour un rapport d'avant la distinction,
  /// son ancien total non distingué.
  int analyses = 0, ecourtees = 0, jeu = 0, nonDistinguees = 0;

  double? get partSous => tours == 0 ? null : toursSous / tours;
}

/// Carte 6 par version (clé : le commit ; la plus récente d'abord, `max` au plus) : tous les poireaux des combats
/// (coéquipiers compris), ou seulement `leek` et ses bulbes.
List<Gaspillage> gaspillageParVersion(
  Iterable<GroupeStats> groupes, {
  String? leek,
  int max = 10,
}) {
  final premiers = _premiers(groupes);
  final by = {
    for (final v in _plusRecentes(premiers).take(max))
      v: Gaspillage(
        v,
        premiers[v]!.aiVersion ?? const {},
        premiers[v]!.premier,
      ),
  };
  for (final g in groupes) {
    final w = by[g.version];
    if (w == null) continue;
    w
      ..combats += g.n
      ..analyses += g.analyses;
    final p = leek == null ? g.gaspillage : g.poireau(leek)?.gaspillage;
    if (p == null) continue;
    w
      ..tours += p.tours
      ..toursSous += p.toursSous
      ..ecourtees += p.ecourtees
      ..jeu += p.jeu
      ..nonDistinguees += p.nonDistinguees;
  }
  return by.values.toList();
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

/// Items équipés lors du combat le plus récent (avec équipement connu) et items utilisés, triés par usage par tour
/// décroissant, puis par clé. Un item n'est compté que sur les tours des combats où il était équipé.
UsageEquipement usageEquipement(Iterable<GroupeStats> groupes, String leek) {
  final out = UsageEquipement();
  final by = <String, UsageItem>{};
  DernierEquipement? dernier;
  for (final g in groupes) {
    final p = g.poireau(leek);
    if (p == null) continue;
    out
      ..combats += p.usageCombats
      ..tours += p.usageTours;
    for (final it in p.items) {
      by.putIfAbsent(it.cle, () => UsageItem(it.cle))
        ..uses += it.u
        ..tours += it.t;
    }
    final d = p.dernier;
    if (d != null &&
        (dernier == null || avant(dernier.t, dernier.id, d.t, d.id))) {
      dernier = d;
    }
  }
  final portes = {...?dernier?.cles};
  for (final it in by.values) {
    it.equipe = portes.contains(it.key);
  }
  // Équipement connu : seulement les items portés aujourd'hui ; sinon tous ceux utilisés.
  out.items.addAll(
    by.values.where((it) => portes.isEmpty || it.equipe).toList()..sort((a, b) {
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

/// Résumé compact des séries des cartes, envoyé à Claude par « Décrypter avec Claude ». Aucune donnée personnelle
/// hormis les noms de poireaux ; chaque groupe porte son nombre de combats `n`. `nomItem` : nom lisible d'un item.
Map<String, Object?> resumePourClaude({
  required List<GroupeStats> groupes,
  required String? leek,
  Set<String>? parmi,
  required int? type,
  required int? jours,
  required String Function(String key) nomItem,
}) {
  final leeks = leek == null
      ? poireauxParCombats(groupes, parmi: parmi).take(4).toList()
      : [leek];
  final versions = bilanVersions(groupes);
  final def = partsDefaites(groupes);
  final eq = leek == null ? null : usageEquipement(groupes, leek);
  return {
    'filtres': {
      'poireau': leek ?? 'tous',
      'type': libelleType(type),
      'periode': jours == null ? 'tout' : '$jours jours',
    },
    'combats': nombreCombats(groupes),
    'progression': [
      for (final l in leeks)
        () {
          final s = ecartGlissant(groupes, l);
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
      for (final (v, x) in debutsVersions(groupes).reversed.take(10))
        {'version': v, 'date': _jourIso(x)},
    ],
    'talent': [
      for (final l in leeks)
        () {
          final t = evolution(groupes, l, 'talent').points;
          final n = evolution(groupes, l, 'level').points;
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
      for (final (i, a) in tranchesTalent(groupes).indexed)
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
      for (final g in gaspillageParVersion(groupes, leek: leek))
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
