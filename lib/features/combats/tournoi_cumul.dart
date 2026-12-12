import 'dart:convert';

/// Cumul de plusieurs tournois aux mêmes builds, profils et adversaires (`engineProbes/{id}`, mode `tournoi`) : les
/// combats de tous les tournois sont repris un par un (`planJson`, `combatsJson`) et les bilans recalculés, comme
/// `tournamentMeasures` côté serveur (`functions/src/tournament.ts`). Les graines sont tirées à chaque tournoi : deux
/// tournois des mêmes réglages s'additionnent. Testé par `test/tournoi_cumul_test.dart`.

/// Signature des réglages d'un tournoi hors nombre de graines : deux tournois ne se cumulent que si elle est égale.
String signatureTournoi(Map doc) {
  final c = doc['config'] as Map? ?? const {};
  return jsonEncode([c['builds'], c['profils'], c['adversaires']]);
}

/// Version de l'IA jouée par un tournoi : « v48 », sinon « commit abc1234 » (tournois d'avant l'enregistrement de la version).
String versionTournoi(Map doc) => doc['version'] is num
    ? 'v${(doc['version'] as num).toInt()}'
    : 'commit ${doc['sha7'] ?? '?'}';

List _json(Object? v) {
  try {
    final x = jsonDecode(v is String ? v : '[]');
    return x is List ? x : const [];
  } catch (_) {
    return const [];
  }
}

num? _mediane(List<num> xs) {
  if (xs.isEmpty) return null;
  final s = [...xs]..sort();
  final m = s.length >> 1;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

Map<String, dynamic> _bilan(List<List> rows) {
  final ok = rows.where((r) => r[1] != null && r[5] == 0).toList();
  final v = ok.where((r) => r[1] == 'n').length;
  final d = ok.where((r) => r[1] == 'e').length;
  final n = ok.length - v - d;
  return {
    'r': ok.length,
    'v': v,
    'd': d,
    'n': n,
    'score': ok.isEmpty ? null : ((v + n / 2) / ok.length * 1000).round() / 10,
    'marge': _mediane([
      for (final r in ok)
        if (r[3] is num) r[3] as num,
    ]),
    'tours': _mediane([
      for (final r in ok)
        if (r[2] is num) r[2] as num,
    ]),
  };
}

/// Mesures cumulées de `docs` (même signature) : mêmes tableaux que le champ `tournoi` écrit par le serveur. Un duel
/// où candidat et adversaire sont identiques ne compte que dans `miroirs`.
Map<String, dynamic> cumulTournois(List<Map> docs) {
  if (docs.isEmpty) return const {};
  final c = docs.first['config'] as Map? ?? const {};
  List<String> noms(String k) => [
    for (final x in (c[k] as List? ?? const [])) '${(x as Map?)?['nom']}',
  ];
  final builds = noms('builds'), profils = noms('profils');
  final adversaires = [
    for (final a in (c['adversaires'] as List? ?? const []))
      [
        builds.indexOf('${(a as Map?)?['build']}'),
        profils.indexOf('${a?['profil']}'),
      ],
  ];
  // Paires (ligne du plan, combat rendu) de tous les tournois.
  final joues = <(List, List)>[];
  for (final d in docs) {
    final rows = {
      for (final r in _json(d['combatsJson']))
        if (r is List && r.length >= 6) '${r[0]}': r,
    };
    for (final p in _json(d['planJson'])) {
      if (p is List && p.length >= 5 && rows.containsKey('${p[0]}')) {
        joues.add((p, rows['${p[0]}']!));
      }
    }
  }
  bool miroir(List p) {
    final a = p[3] is int && p[3] >= 0 && p[3] < adversaires.length
        ? adversaires[p[3] as int]
        : const [-1, -1];
    return a[0] == p[1] && a[1] == p[2];
  }

  const pos = {'b': 1, 'p': 2, 'a': 3};
  List<Map<String, dynamic>> groupe(List<String> axes) {
    final g = <String, List<List>>{};
    final cles = <String, Map<String, dynamic>>{};
    for (final (p, r) in joues) {
      if (miroir(p)) continue;
      final k = axes.map((x) => p[pos[x]!]).join('|');
      (g[k] ??= []).add(r);
      cles[k] ??= {for (final x in axes) x: p[pos[x]!]};
    }
    return [
      for (final e in g.entries) {...cles[e.key]!, ..._bilan(e.value)},
    ];
  }

  return {
    'candidats': groupe(['b', 'p']),
    'builds': groupe(['b']),
    'profils': groupe(['p']),
    'adversaires': groupe(['a']),
    'buildAdversaire': groupe(['b', 'a']),
    'profilAdversaire': groupe(['p', 'a']),
    'miroirs': _bilan([
      for (final (p, r) in joues)
        if (miroir(p)) r,
    ]),
  };
}
