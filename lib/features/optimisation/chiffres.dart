/// Lecture tolérante et mise en forme de ce que le serveur range à côté des conseils de Claude (`functions/src/advice.ts`) :
/// les chiffres d'un conseil (`chiffres`), le résumé du calcul du fil (`dossier`) et le conseil de profil (`profil`).
/// Un champ absent, nul ou d'un type inattendu (fils anciens) est ignoré, jamais remplacé par une valeur inventée.
/// Logique pure, testée par `test/chiffres_test.dart`.
library;

/// Objectifs du tour type, dans l'ordre du serveur (`turnModel.OBJECTIVES`).
const objectifs = ['degats', 'soin', 'bouclierAbsolu', 'bouclierRelatif'];

const _parTour = {
  'degats': 'dégâts par tour',
  'soin': 'soin par tour',
  'bouclierAbsolu': 'bouclier absolu par tour',
  'bouclierRelatif': '% de bouclier relatif par tour',
};

const _noms = {
  'degats': 'Dégâts',
  'soin': 'Soin',
  'bouclierAbsolu': 'Bouclier absolu',
  'bouclierRelatif': 'Bouclier relatif',
};

/// Nombre au format français : virgule décimale, `decimales` au plus (zéros finaux retirés), milliers séparés par
/// une espace fine insécable.
String nombreFr(num v, {int decimales = 1}) {
  if (!v.isFinite) return '?';
  final parts = v.abs().toStringAsFixed(decimales).split('.');
  final ent = parts[0];
  final frac = parts.length > 1
      ? parts[1].replaceFirst(RegExp(r'0+$'), '')
      : '';
  final b = StringBuffer();
  for (var i = 0; i < ent.length; i++) {
    if (i > 0 && (ent.length - i) % 3 == 0) b.write(' ');
    b.write(ent[i]);
  }
  final corps = frac.isEmpty ? '$b' : '$b,$frac';
  return v < 0 && corps != '0' ? '-$corps' : corps;
}

String _signe(num v) => v > 0 ? '+${nombreFr(v)}' : nombreFr(v);

num? _num(Object? v) => v is num && v.isFinite ? v : null;

List<String> _textes(Object? v) => [
  if (v is List)
    for (final x in v)
      if (x is String && x.trim().isNotEmpty) x,
];

/// Gain d'un objectif : valeurs par tour avant et après le changement ; `pct` nul quand `avant` vaut 0.
typedef Gain = ({String objectif, num avant, num apres, num delta, num? pct});

/// Chiffres d'un conseil. `source` : `dossier` (option d'objet) ou `calcul` (répartition du capital).
typedef Chiffres = ({
  String source,
  List<Gain> gains,
  num? prix,
  String? obtention,
  List<String> perteNonChiffree,
  List<String> effetsNonChiffres,
});

/// `chiffres` d'un message, ou null s'il est absent ou illisible. Gains dans l'ordre des objectifs, inconnus ensuite.
Chiffres? lireChiffres(Object? raw) {
  if (raw is! Map) return null;
  final gains = <Gain>[];
  final g = raw['gains'];
  if (g is Map) {
    final cles = [
      ...objectifs.where(g.containsKey),
      ...g.keys.whereType<String>().where((k) => !objectifs.contains(k)),
    ];
    for (final k in cles) {
      final x = g[k];
      if (x is! Map) continue;
      final avant = _num(x['avant']);
      final apres = _num(x['apres']);
      if (avant == null || apres == null) continue;
      gains.add((
        objectif: k,
        avant: avant,
        apres: apres,
        delta: _num(x['delta']) ?? apres - avant,
        pct: _num(x['pct']),
      ));
    }
  }
  final obtention = raw['obtention'];
  return (
    source: raw['source'] is String ? raw['source'] as String : '',
    gains: gains,
    prix: _num(raw['prix']),
    obtention: obtention == 'inventaire' || obtention == 'a-acheter'
        ? obtention as String
        : null,
    perteNonChiffree: _textes(raw['perteNonChiffree']),
    effetsNonChiffres: _textes(raw['effetsNonChiffres']),
  );
}

/// « +49,6 dégâts par tour (+99 %) : 49,9 → 99,5 ».
String ligneGain(Gain g) {
  final pct = g.pct == null ? '' : ' (${_signe(g.pct!.round())} %)';
  return '${_signe(g.delta)} ${_parTour[g.objectif] ?? g.objectif}$pct : '
      '${nombreFr(g.avant)} → ${nombreFr(g.apres)}';
}

/// Prix ou « déjà dans l'inventaire » ; null quand rien n'est à acheter (capital) ou que le prix est inconnu.
String? lignePrix(Chiffres c) {
  if (c.obtention == 'inventaire') return 'Déjà dans l\'inventaire';
  if (c.obtention == 'a-acheter' && c.prix != null) {
    return c.prix == 0
        ? 'Déjà dans l\'inventaire'
        : 'Prix : ${nombreFr(c.prix!, decimales: 0)} habs';
  }
  return null;
}

/// Lignes sous le texte de Claude : un objectif par ligne, puis prix et effets non chiffrés.
List<String> lignesChiffres(Chiffres c) => [
  if (c.gains.isEmpty) 'Aucun gain chiffré au tour type.',
  for (final g in c.gains) ligneGain(g),
  ?lignePrix(c),
  if (c.effetsNonChiffres.isNotEmpty)
    'Non chiffré : ${c.effetsNonChiffres.join(' ; ')}',
  if (c.perteNonChiffree.isNotEmpty)
    'Perdu avec l\'objet retiré, non chiffré : ${c.perteNonChiffree.join(' ; ')}',
];

/// Résumé du calcul d'un fil (`advice/{id}.dossier`).
typedef Dossier = ({
  Map<String, num> tour,
  num? pt,
  Map<String, List<(String, num)>> plans,
  bool boucliersConnus,
  num? bouclierAbsolu,
  num? bouclierRelatif,
  int? candidats,
  String? ecartes,
  String? compatEtat,
  String? compatDetail,
  int? combats,
  List<String> limites,
});

/// `dossier` d'un fil, ou null s'il est absent ou illisible.
Dossier? lireDossier(Object? raw) {
  if (raw is! Map) return null;
  final t = raw['tourActuel'] is Map ? raw['tourActuel'] as Map : const {};
  final p = t['plans'] is Map ? t['plans'] as Map : const {};
  final b = raw['boucliersAdverses'] is Map
      ? raw['boucliersAdverses'] as Map
      : const {};
  final c = raw['compatibilite'] is Map
      ? raw['compatibilite'] as Map
      : const {};
  final source = b['source'];
  return (
    tour: {
      for (final o in objectifs)
        if (_num(t[o]) != null) o: _num(t[o])!,
    },
    pt: _num(t['pt']),
    plans: {
      for (final o in objectifs)
        if (p[o] is List)
          o: [
            for (final u in p[o] as List)
              if (u is Map &&
                  u['objet'] is String &&
                  _num(u['parTour']) != null)
                (u['objet'] as String, _num(u['parTour'])!),
          ],
    },
    // Source absente ou « inconnus : … » : boucliers non mesurés (dégâts comptés sans bouclier adverse).
    boucliersConnus: source is String && !source.startsWith('inconnus'),
    bouclierAbsolu: _num(b['absolu']),
    bouclierRelatif: _num(b['relatif']),
    candidats: _num(raw['candidats'])?.toInt(),
    ecartes: raw['ecartes'] is String ? raw['ecartes'] as String : null,
    compatEtat: c['etat'] is String ? c['etat'] as String : null,
    compatDetail: c['detail'] is String ? c['detail'] as String : null,
    combats: _num(raw['combats'])?.toInt(),
    limites: _textes(raw['limites']),
  );
}

/// Une ligne par objectif non nul du tour type : valeur par tour, puis les objets du plan et leurs usages par tour.
List<String> lignesTour(Dossier d) => [
  for (final o in objectifs)
    if ((d.tour[o] ?? 0) > 0)
      '${_noms[o]} : ${nombreFr(d.tour[o]!)}${o == 'bouclierRelatif' ? ' %' : ''} par tour'
          '${(d.plans[o] ?? const []).isEmpty ? '' : ' · ${d.plans[o]!.map((u) => '${u.$1} ×${nombreFr(u.$2, decimales: 2)}').join(', ')}'}',
];

String ligneBoucliers(Dossier d) {
  if (!d.boucliersConnus) {
    return 'Boucliers des adversaires : inconnus (dégâts comptés sans bouclier adverse).';
  }
  return 'Boucliers des adversaires (médiane) : ${nombreFr(d.bouclierAbsolu ?? 0)} absolu, '
      '${nombreFr(d.bouclierRelatif ?? 0)} % relatif.';
}

String ligneCombats(Dossier d) {
  final n = d.combats;
  if (n == null) return 'Combats : aucun échantillon lisible.';
  return 'Combats : $n avec l\'équipement actuel'
      '${n < 20 ? ' (échantillon fragile, moins de 20)' : ''}.';
}

const _compat = {
  'lue': 'table lue',
  'absente': 'table absente du dépôt d\'IA',
  'illisible': 'table illisible',
  'schema-inconnu': 'format de table inconnu',
  'sans-depot': 'aucun dépôt d\'IA choisi',
};

String? ligneCompat(Dossier d) {
  if (d.compatEtat == null) return null;
  final detail = d.compatDetail;
  return 'Compatibilité avec l\'IA : ${_compat[d.compatEtat] ?? d.compatEtat}'
      '${detail == null || detail.isEmpty || detail == _compat[d.compatEtat] ? '' : ' ($detail)'}.';
}

/// Conseil de profil prêt pour `requestAiChange` : poireau, poids (clé → niveau nommé) et raison de Claude.
typedef ProfilConseil = ({int leekId, Map<String, String> poids, String note});

/// `profil` d'un fil ou d'une réponse, ou null s'il est absent, illisible ou sans poids.
ProfilConseil? lireProfil(Object? raw) {
  if (raw is! Map || raw['kind'] != 'profil') return null;
  final id = _num(raw['leekId']);
  final w = raw['weights'];
  if (id == null || w is! Map) return null;
  final poids = <String, String>{
    for (final e in w.entries)
      if (e.key is String && e.value is String)
        e.key as String: e.value as String,
  };
  if (poids.isEmpty) return null;
  return (
    leekId: id.toInt(),
    poids: poids,
    note: raw['note'] is String ? raw['note'] as String : '',
  );
}

/// Raison du retrait d'un conseil sans les identifiants internes d'option (« c2-1 ») que le serveur écrivait avant
/// décembre 2026 : il rend désormais des phrases lisibles ; gardé pour les fils déjà rangés.
String raisonLisible(String r) => r
    .replaceFirst(RegExp(r'^option « .*? » absente du dossier : '), '')
    .replaceAll(RegExp(r"l'option \S+ du dossier"), 'l\'objet chiffré par HQ');

/// Date d'un fil : « 10/12 à 14h05 », l'année ajoutée hors de l'année en cours.
String dateFil(DateTime? d, DateTime maintenant) {
  if (d == null) return '…';
  final an = d.year == maintenant.year ? '' : '/${d.year}';
  return '${d.day}/${d.month}$an à ${d.hour}h${d.minute.toString().padLeft(2, '0')}';
}
