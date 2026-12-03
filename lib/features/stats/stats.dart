import 'dart:math';

/// Score attendu (formule de type Elo sur le talent moyen de chaque camp) : probabilité de victoire attendue.
double expectedScore(num usTalent, num themTalent) =>
    1 / (1 + pow(10, (themTalent - usTalent) / 400));

/// Agrégat d'un groupe de combats.
class Agg {
  int n = 0, wins = 0, draws = 0, losses = 0;
  double _score = 0, _expected = 0;
  int _weighted = 0; // combats où les deux talents sont connus

  void add(String? result, double? expected) {
    n++;
    final s = switch (result) {
      'win' => 1.0,
      'draw' => 0.5,
      _ => 0.0,
    };
    if (result == 'win') wins++;
    if (result == 'draw') draws++;
    if (result == 'loss') losses++;
    if (expected != null) {
      _weighted++;
      _score += s;
      _expected += expected;
    }
  }

  double get winRate => n == 0 ? 0 : wins / n;

  /// Score réel moins score attendu, moyen par combat : > 0 = mieux que ce que l'écart de talent prédit.
  double? get delta => _weighted == 0 ? null : (_score - _expected) / _weighted;
  double? get expected => _weighted == 0 ? null : _expected / _weighted;
  bool get fragile => n < 20;
}

double? _avgTalent(List? side) {
  final t = (side ?? [])
      .map((x) => (x as Map)['talent'])
      .whereType<num>()
      .toList();
  return t.isEmpty ? null : t.reduce((a, b) => a + b) / t.length;
}

double? fightExpected(Map<String, dynamic> f) {
  final us = _avgTalent(f['us'] as List?),
      them = _avgTalent(f['them'] as List?);
  return us == null || them == null ? null : expectedScore(us, them);
}

/// Groupe les combats par clé ; une clé `null` exclut le combat, une liste le compte dans chaque groupe.
Map<String, Agg> groupBy(
  Iterable<Map<String, dynamic>> fights,
  Object? Function(Map<String, dynamic>) key,
) {
  final out = <String, Agg>{};
  for (final f in fights) {
    final k = key(f);
    final keys = k == null
        ? const <String>[]
        : (k is Iterable ? k.map((e) => '$e') : ['$k']);
    final e = fightExpected(f);
    for (final kk in keys.toSet()) {
      out.putIfAbsent(kk, Agg.new).add(f['result'] as String?, e);
    }
  }
  return out;
}

/// Tranche d'un écart de niveau (adversaire − nous).
String levelGapBucket(num gap) => gap <= -20
    ? 'adversaire plus faible de 20+'
    : gap <= -5
    ? 'adversaire plus faible de 5 à 19'
    : gap < 5
    ? 'niveaux proches (±4)'
    : gap < 20
    ? 'adversaire plus fort de 5 à 19'
    : 'adversaire plus fort de 20+';
