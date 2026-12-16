import 'dart:math';

/// Calculs du tournoi d'IA de Leek Wars, sans Flutter : manches d'une semaine, score de manche pondéré par les combats,
/// comparaison avec la semaine précédente. Les lignes viennent de `aiTournamentResults` (une ligne par compte, manche et
/// nuit : les victoires, nuls, défaites et le score d'une ligne sont ceux de cette nuit seule) et de `aiTournamentGeneral`
/// (classement général d'un compte pour une semaine).

const modesTournoi = {
  1: 'Solo',
  2: 'Éleveur',
  3: 'Battle royale',
  4: 'Équipe',
  5: 'Guerre',
};

/// Manches d'une semaine de tournoi.
const manchesParSemaine = 6;

/// Équipe et Guerre : nos coéquipiers sont les IA d'autres éleveurs, le résultat n'est pas celui de notre IA seule.
bool modeEquipe(int? mode) => mode == 4 || mode == 5;

const _mois = [
  'janv.',
  'févr.',
  'mars',
  'avr.',
  'mai',
  'juin',
  'juil.',
  'août',
  'sept.',
  'oct.',
  'nov.',
  'déc.',
];

/// « 7 déc. » depuis « 2026-12-07 », avec l'année si elle n'est pas celle de `maintenant` (« 7 déc. 2025 »).
String jourCourt(String semaine, {DateTime? maintenant}) {
  final d = DateTime.tryParse(semaine);
  if (d == null) return semaine;
  final annee = d.year != (maintenant ?? DateTime.now()).year
      ? ' ${d.year}'
      : '';
  return '${d.day} ${_mois[d.month - 1]}$annee';
}

String rangTexte(Object? position, Object? participants) =>
    '${position == 1 ? '1er' : '${position}e'}${participants is int ? ' sur $participants' : ''}';

/// Score de manche : moyenne des scores des nuits pondérée par leurs combats, et total des combats. Null sans combat.
/// Le score de Leek Wars n'est pas (V + N/2) / combats (en Battle royale, il compte le rang dans chaque combat) : on
/// garde donc celui de chaque nuit.
({double score, int combats})? scorePondere(
  Iterable<Map<String, dynamic>> nuits,
) {
  var somme = 0.0, combats = 0;
  for (final l in nuits) {
    final s = l['score'], n = l['fights'];
    if (s is! num || n is! int || n <= 0) continue;
    somme += s * n;
    combats += n;
  }
  return combats == 0 ? null : (score: somme / combats, combats: combats);
}

enum Verdict { mieux, pareil, moinsBien }

/// Compare deux scores de manche (de 0 à 1) sur `n` et `nAvant` combats : pareil si l'écart reste sous la marge d'erreur
/// à 95 % des deux mesures combinées, 1,96 · √(p(1-p)/n + q(1-q)/m).
Verdict verdict(double p, int n, double pAvant, int nAvant) {
  final marge = 1.96 * sqrt(p * (1 - p) / n + pAvant * (1 - pAvant) / nAvant);
  final ecart = p - pAvant;
  if (ecart.abs() <= marge) return Verdict.pareil;
  return ecart > 0 ? Verdict.mieux : Verdict.moinsBien;
}

/// Une manche du tournoi : ses lignes par compte puis par nuit (`lignes[fermier][nuit]`).
class MancheIa {
  MancheIa(this.id, this.semaine, this.numero, this.mode);
  final int id;
  final String semaine;
  final int numero;
  final int? mode;

  /// Rang d'apparition du mode dans la semaine : 2 pour la deuxième manche Guerre.
  int rangMode = 1;
  final Map<int, Map<int, Map<String, dynamic>>> lignes = {};

  String get nomMode => modesTournoi[mode] ?? 'mode inconnu';
  String get titre => 'Manche $numero · $nomMode';

  /// Nuit 4 relevée pour au moins un compte : le classement final est connu.
  bool get finie => lignes.values.any((n) => n.containsKey(4));

  /// « 7 déc. », ou « 7 déc. (2) » pour la deuxième manche du même mode dans la semaine.
  String etiquette({DateTime? maintenant}) =>
      '${jourCourt(semaine, maintenant: maintenant)}${rangMode > 1 ? ' ($rangMode)' : ''}';

  ({double score, int combats})? score(int fermier) =>
      lignes[fermier] == null ? null : scorePondere(lignes[fermier]!.values);
}

/// Manches relevées, triées par semaine puis par numéro ; les lignes « absent » (compte non classé) sont écartées.
List<MancheIa> manchesIa(Iterable<Map<String, dynamic>> lignes) {
  final parId = <int, MancheIa>{};
  for (final l in lignes) {
    final id = l['roundId'], nuit = l['night'], fermier = l['farmerId'];
    if (id is! int || nuit is! int || fermier is! int) continue;
    final m = parId.putIfAbsent(
      id,
      () => MancheIa(
        id,
        '${l['week'] ?? ''}',
        l['round'] is int ? l['round'] as int : 0,
        l['mode'] is int ? l['mode'] as int : null,
      ),
    );
    if (l['absent'] == true || l['position'] is! int) continue;
    m.lignes.putIfAbsent(fermier, () => {})[nuit] = l;
  }
  final toutes = parId.values.toList()
    ..sort((a, b) {
      final s = a.semaine.compareTo(b.semaine);
      if (s != 0) return s;
      final n = a.numero.compareTo(b.numero);
      return n != 0 ? n : a.id.compareTo(b.id);
    });
  final vus = <String, int>{};
  for (final m in toutes) {
    m.rangMode = vus.update(
      '${m.semaine}/${m.mode}',
      (v) => v + 1,
      ifAbsent: () => 1,
    );
  }
  return toutes;
}

/// Semaines connues, de la plus ancienne à la plus récente, depuis les classements des manches et le classement général.
List<String> semainesTournoi(
  Iterable<Map<String, dynamic>> resultats,
  Iterable<Map<String, dynamic>> general,
) => {
  for (final l in [...resultats, ...general])
    if (l['week'] is String && (l['week'] as String).isNotEmpty)
      l['week'] as String,
}.toList()..sort();

/// Même manche la semaine précédente : même mode, même rang d'apparition (1re Guerre ↔ 1re Guerre), dans la semaine qui
/// précède celle de `m` parmi `semaines`. Null si cette semaine n'a pas de telle manche.
MancheIa? manchePrecedente(
  MancheIa m,
  List<MancheIa> manches,
  List<String> semaines,
) {
  final i = semaines.indexOf(m.semaine);
  if (i < 1) return null;
  final avant = semaines[i - 1];
  for (final x in manches) {
    if (x.semaine == avant && x.mode == m.mode && x.rangMode == m.rangMode) {
      return x;
    }
  }
  return null;
}

/// Semaine pas terminée : Leek Wars le dit (`finished` du classement général) ; sans classement général, une manche
/// relevée sans sa nuit 4. Une semaine finie dont une nuit manque au relevé n'est pas « en cours ».
bool semaineEnCours(
  String semaine,
  Iterable<Map<String, dynamic>> general,
  Iterable<MancheIa> manches,
) {
  final g = general.where((g) => g['week'] == semaine).toList();
  if (g.any((g) => g['finished'] == true)) return false;
  if (g.any((g) => g['finished'] == false)) return true;
  return manches.any((m) => m.semaine == semaine && !m.finie);
}

/// Rang d'un compte dans une manche : rang final (nuit 4), sinon celui de la dernière nuit relevée.
String rangManche(Map<int, Map<String, dynamic>> nuits) {
  final l4 = nuits[4];
  if (l4 != null) return rangTexte(l4['position'], l4['participants']);
  final faites = nuits.keys.toList()..sort();
  if (faites.isEmpty) return 'pas classé';
  final n = faites.last, l = nuits[n]!;
  return 'après $n nuit${n > 1 ? 's' : ''} sur 4 : ${rangTexte(l['position'], l['participants'])}';
}

/// Ligne du classement général d'un compte : « 56e sur 170 · 635 points · 6 manches sur 6 ».
String texteGeneral(Map<String, dynamic>? g) {
  if (g == null || g['position'] is! int) return 'pas encore classé';
  final places = g['places'] is Map ? (g['places'] as Map).length : 0;
  return [
    rangTexte(g['position'], g['participants']),
    if (g['total'] is num) '${(g['total'] as num).round()} points',
    places >= manchesParSemaine
        ? '$places manches sur $manchesParSemaine'
        : '$places manche${places > 1 ? 's' : ''} sur $manchesParSemaine jouée${places > 1 ? 's' : ''}',
  ].join(' · ');
}

/// Score en pour cent arrondi : « 71 % ».
String pourCent(double score) => '${(score * 100).round()} %';

/// Avertissement à montrer avec le résultat d'une manche de ce mode, null s'il n'y en a pas.
String? mentionMode(int? mode) => switch (mode) {
  3 => 'Au hasard : 1 victoire sur 10.',
  4 || 5 => 'Résultat d\'équipe : coéquipiers d\'autres éleveurs.',
  _ => null,
};

/// Nom de l'adversaire d'un combat : « éleveur masqué » pour « Farmer@129773 » (Leek Wars cache son nom), null s'il
/// n'y en a pas (Équipe).
String? adversaire(Object? nom) {
  if (nom is! String || nom.isEmpty) return null;
  return nom.startsWith('Farmer@') ? 'éleveur masqué' : nom;
}

/// Combats d'une manche dans l'ordre d'affichage : défaites d'abord, puis du plus récent au plus ancien.
List<Map<String, dynamic>> trierCombats(
  Iterable<Map<String, dynamic>> combats,
) => combats.toList()
  ..sort((a, b) {
    final d = (b['result'] == 'loss' ? 1 : 0).compareTo(
      a['result'] == 'loss' ? 1 : 0,
    );
    if (d != 0) return d;
    return ((b['date'] as num?) ?? 0).compareTo((a['date'] as num?) ?? 0);
  });

/// « 16/12 08:14 », avec l'année si elle n'est pas celle de `maintenant` (« 16/12/2025 08:14 »).
String dateHeure(DateTime d, {DateTime? maintenant}) {
  String deux(int v) => v.toString().padLeft(2, '0');
  final annee = d.year != (maintenant ?? DateTime.now()).year
      ? '/${d.year}'
      : '';
  return '${deux(d.day)}/${deux(d.month)}$annee ${deux(d.hour)}:${deux(d.minute)}';
}
