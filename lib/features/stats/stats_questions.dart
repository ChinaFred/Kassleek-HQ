import 'dart:math';

import 'stats.dart';
import 'stats_jours.dart';

/// Calculs purs des questions stratégiques à Claude (écran Statistiques) : maximum d'usages par tour, dégâts par PT,
/// questions suggérées, lecture d'une réponse rangée. Testés par `test/questions_test.dart`.
///
/// [maxParTour] et [degatsParPT] existent aussi côté serveur (`functions/src/statsQuestions.ts`, contexte envoyé à
/// Claude) : cas partagés dans `functions/test/fixtures/stats-questions.json`, un changement se fait des deux côtés.

/// Questions par fil, comme le serveur (`MAX_QUESTIONS`).
const maxQuestionsFil = 10;

/// Longueur maximale d'une question, comme le serveur (`MAX_QUESTION`).
const maxLongueurQuestion = 1000;

/// Poireaux envoyés au plus pour un fil, comme le serveur (`MAX_LEEKS`).
const maxPoireauxFil = 8;

num? _num(Object? v) => v is num && v.isFinite ? v : null;
double _r1(double v) => (v * 10).round() / 10;

/// Usages maximum d'un objet par tour : le plus petit des plafonds connus (recharge r > 0 : 1 / r, un usage tous les r tours ; usages par
/// tour du catalogue ; PT / coût, arrondi en dessous). Une puce sans recharge se relance dans le même tour. Null si
/// aucun plafond n'est connu ou si l'objet coûte plus que les PT.
double? maxParTour(Map? item, Object? tp) {
  final bornes = <double>[];
  final cd = _num(item?['cooldown']);
  if (cd != null && cd > 0) bornes.add(1 / cd);
  final maxUses = _num(item?['maxUses']);
  if (maxUses != null && maxUses > 0) bornes.add(maxUses.toDouble());
  final cost = _num(item?['cost']);
  final pt = _num(tp);
  if (cost != null && cost > 0 && pt != null && pt > 0) {
    bornes.add((pt / cost).floorToDouble());
  }
  if (bornes.isEmpty) return null;
  final m = bornes.reduce(min);
  return m > 0 ? m : null;
}

/// Part du maximum possible en % arrondi ; null si l'un des deux manque.
int? pctDuMax(double? parTour, double? max) =>
    parTour == null || max == null || max <= 0
    ? null
    : (100 * parTour / max).round();

/// Dégâts directs moyens par PT : effets de type 1 × (1 + force / 100), critique moyen (agilité / 1000, × 1,3),
/// chaque effet arrondi au dixième comme le serveur. Null sans caractéristiques, sans coût ou sans effet de dégâts.
double? degatsParPT(Map? item, Map? stats) {
  final cost = _num(item?['cost']);
  if (stats == null || cost == null || cost <= 0) return null;
  final effets = ((item?['effects'] as List?) ?? const [])
      .whereType<Map>()
      .where((e) => _num(e['id']) == 1)
      .toList();
  if (effets.isEmpty) return null;
  final force = _num(stats['strength']) ?? 0;
  final agilite = _num(stats['agility']) ?? 0;
  final crit = 1 + 0.3 * min(1, agilite / 1000);
  var total = 0.0;
  for (final e in effets) {
    final base = (_num(e['value1']) ?? 0) + (_num(e['value2']) ?? 0) / 2;
    total += _r1(base * (1 + force / 100) * crit);
  }
  return _r1(total / cost);
}

/// Raison affichée en infobulle quand [degatsParPT] est null.
String raisonSansDegats(Map? item, Map? stats) {
  if (item == null) return 'Objet absent du catalogue.';
  if (stats == null) {
    return 'Caractéristiques du poireau inconnues : lance une synchro.';
  }
  final cost = _num(item['cost']);
  if (cost == null || cost <= 0) return 'Coût en PT inconnu.';
  return 'Pas de dégâts directs (soin, bouclier, boost ou poison).';
}

/// Raison affichée en infobulle quand [maxParTour] est null.
String raisonSansMax(Map? item, Object? tp) {
  if (item == null) return 'Objet absent du catalogue.';
  final cost = _num(item['cost']);
  final pt = _num(tp);
  if (cost != null && pt != null && cost > pt) {
    return 'Coûte plus que les PT du poireau.';
  }
  return 'Recharge, usages par tour et PT inconnus.';
}

String _nombre(double v) {
  final r = _r1(v);
  return r == r.roundToDouble() ? '${r.round()}' : '$r'.replaceAll('.', ',');
}

/// Question pré-remplie par l'icône d'aide d'une carte.
String questionSurCarte(String titre) =>
    'Carte « $titre » : que montre-t-elle sur ces combats, et que faire en priorité ?';

/// Jusqu'à 3 questions suggérées, tirées des cartes : objet le plus utilisé (part de son maximum, poireau choisi
/// seulement), version la plus récente en baisse, plus grande cause de défaite.
List<String> questionsSuggerees({
  required List<GroupeStats> groupes,
  required String? leek,
  required Map<String, dynamic> catalog,
  required Map? stats,
  required String Function(String key) nomItem,
}) {
  final out = <String>[];
  if (leek != null) {
    final eq = usageEquipement(groupes, leek);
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
  final versions = bilanVersions(groupes);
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
  final def = partsDefaites(groupes);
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

/// Libellé du périmètre d'un fil : « Kassbi · Solo · 30 jours ».
String libellePerimetre(String scope, Map filtres) {
  String maj(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
  return '$scope · ${maj('${filtres['type'] ?? '?'}')} · ${maj('${filtres['periode'] ?? '?'}')}';
}

/// Fait cité par Claude : chiffre, texte, échantillon.
class FaitStats {
  const FaitStats(this.texte, this.chiffre, this.n);
  final String texte, chiffre;
  final int? n;
}

/// Suite proposée : `ticket-ia`, `equipement` ou `analyse-combats`.
class SuiteStats {
  const SuiteStats(this.type, this.libelle, this.detail);
  final String type, libelle, detail;
}

/// Réponse rangée dans `statsThreads/{id}/messages` (sortie nettoyée par le serveur).
class ReponseStats {
  const ReponseStats({
    required this.verdict,
    required this.reponse,
    required this.faits,
    required this.limites,
    required this.suites,
  });

  /// `oui`, `non`, `ca-depend` ou `donnees-insuffisantes`.
  final String verdict;
  final String reponse;
  final List<FaitStats> faits;
  final List<String> limites;
  final List<SuiteStats> suites;
}

const _verdicts = ['oui', 'non', 'ca-depend', 'donnees-insuffisantes'];
const _suites = ['ticket-ia', 'equipement', 'analyse-combats'];

/// Lit une réponse rangée ; un verdict ou une suite inconnus sont écartés (verdict : « données insuffisantes »).
ReponseStats reponseDe(Map m) => ReponseStats(
  verdict: _verdicts.contains(m['verdict'])
      ? m['verdict'] as String
      : 'donnees-insuffisantes',
  reponse: '${m['reponse'] ?? ''}',
  faits: [
    for (final f in ((m['faits'] as List?) ?? const []).whereType<Map>())
      FaitStats(
        '${f['texte'] ?? ''}',
        '${f['chiffre'] ?? ''}',
        (f['n'] as num?)?.toInt(),
      ),
  ],
  limites: [
    for (final l in (m['limites'] as List?) ?? const [])
      if (l is String && l.isNotEmpty) l,
  ],
  suites: [
    for (final s in ((m['suites'] as List?) ?? const []).whereType<Map>())
      if (_suites.contains(s['type']))
        SuiteStats(
          s['type'] as String,
          '${s['libelle'] ?? ''}',
          '${s['detail'] ?? ''}',
        ),
  ],
);
