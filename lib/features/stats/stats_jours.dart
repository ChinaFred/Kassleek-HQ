/// Totaux de l'écran Statistiques calculés par le serveur : lecture des documents du jour `statsJours/{uid}_{jour}`
/// (`functions/src/statsDays.ts`), jours civils de Paris, période et filtres. Fonctions pures, testées par
/// `test/stats_jours_test.dart` contre l'ancien calcul sur la liste des combats.
///
/// Un document porte un groupe par sorte × version × composition (noms triés de nos poireaux dans `us`) : un combat
/// fermier ou équipe n'y est compté qu'une fois. Tous les combats d'un groupe contiennent tous les poireaux de sa
/// composition : le filtre poireau garde les groupes dont la composition le contient, le filtre compte (ou tous nos
/// poireaux) ceux dont la composition croise ses poireaux. Les cartes (`stats.dart`) se calculent sur ces groupes.
library;

/// Version du schéma des documents du jour que l'app sait lire : même valeur que `SCHEMA` (serveur,
/// `functions/src/statsDays.ts`), vérifiée par `functions/test/fixtures/stats-days.json`. Un document d'un autre schéma
/// est ignoré ([StatsPeriode.ignores]).
const schemaStatsJours = 1;

/// Décalage de Paris sur l'UTC à l'instant [utc] : heure d'été (UTC+2) du dernier dimanche de mars à 1 h UTC au dernier
/// dimanche d'octobre à 1 h UTC, sinon UTC+1 (règle de l'Union européenne). Aucun paquet de fuseaux : la règle suffit.
Duration _decalageParis(DateTime utc) {
  DateTime dernierDimanche(int mois) {
    final fin = DateTime.utc(utc.year, mois + 1, 0);
    return DateTime.utc(utc.year, mois, fin.day - fin.weekday % 7, 1);
  }

  final ete =
      !utc.isBefore(dernierDimanche(3)) && utc.isBefore(dernierDimanche(10));
  return Duration(hours: ete ? 2 : 1);
}

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Jour civil de Paris (`2026-12-10`) d'une date de combat en secondes Unix. Même règle que `dayKey` (serveur).
String jourParis(num date) {
  final utc = DateTime.fromMillisecondsSinceEpoch(
    date.toInt() * 1000,
    isUtc: true,
  );
  return _iso(utc.add(_decalageParis(utc)));
}

/// Premier jour d'une période de [jours] jours : aujourd'hui (à Paris) et les [jours] jours civils pleins qui précèdent.
/// « 30 j » couvre donc 31 documents du jour.
String premierJour(DateTime maintenant, int jours) {
  final j = jourParis(maintenant.millisecondsSinceEpoch ~/ 1000);
  final d = DateTime.utc(
    int.parse(j.substring(0, 4)),
    int.parse(j.substring(5, 7)),
    int.parse(j.substring(8, 10)) - jours,
  );
  return _iso(d);
}

/// Sommes de `Agg` d'un groupe (V/N/D, résultats inconnus, combats pondérés, scores réel et attendu, variance).
typedef SommesAgg = ({
  int wins,
  int draws,
  int losses,
  int unknown,
  int rated,
  double score,
  double expected,
  double variance,
});

/// Tours sous les PT max et coupures (carte 6).
typedef Pertes = ({
  int tours,
  int toursSous,
  int ecourtees,
  int jeu,
  int nonDistinguees,
});

/// Dernière valeur d'un poireau dans un groupe (talent ou niveau) : date et id du combat, valeur, combats où elle est connue.
typedef DerniereValeur = ({int t, int id, double v, int n});

/// Usage d'un item dans un groupe : usages et tours des combats où il était équipé ou utilisé.
typedef UsageCle = ({String cle, int u, int t});

/// Équipement du dernier combat d'un groupe qui en porte un : date et id du combat, clés du catalogue.
typedef DernierEquipement = ({int t, int id, List<String> cles});

int _int(Object? v) => (v as num).toInt();
double _double(Object? v) => (v as num).toDouble();
Map _map(Object? v) => v as Map;
List _list(Object? v) => v as List;

/// Id d'un combat, 0 s'il manque : départage des égalités de date, comme le serveur.
int _id(Object? v) => (v as num?)?.toInt() ?? 0;

Pertes _pertes(Map m) => (
  tours: _int(m['tours']),
  toursSous: _int(m['toursSous']),
  ecourtees: _int(m['ecourtees']),
  jeu: _int(m['jeu']),
  nonDistinguees: _int(m['nonDistinguees']),
);

DerniereValeur? _derniere(Object? v) {
  if (v == null) return null;
  final m = _map(v);
  return (
    t: _int(m['t']),
    id: _id(m['id']),
    v: _double(m['v']),
    n: _int(m['n']),
  );
}

/// (date, id) de `a` avant celui de `b`.
bool avant(int ta, int ida, int tb, int idb) => ta != tb ? ta < tb : ida < idb;

/// Un de nos poireaux (ou un coéquipier d'un autre fermier) dans un groupe.
class PoireauJour {
  PoireauJour._(Map m)
    : nom = m['nom'] as String,
      talent = _derniere(m['talent']),
      niveau = _derniere(m['niveau']),
      gaspillage = _pertes(_map(m['gaspillage'])),
      usageCombats = _int(_map(m['usage'])['combats']),
      usageTours = _int(_map(m['usage'])['tours']),
      items = [
        for (final it in _list(_map(m['usage'])['items']).cast<Map>())
          (cle: it['cle'] as String, u: _int(it['u']), t: _int(it['t'])),
      ],
      dernier = switch (_map(m['usage'])['dernier']) {
        null => null,
        final Object d => (
          t: _int(_map(d)['t']),
          id: _id(_map(d)['id']),
          cles: _list(_map(d)['cles']).cast<String>().toList(),
        ),
      };

  final String nom;
  final DerniereValeur? talent, niveau;

  /// Le poireau et ses bulbes.
  final Pertes gaspillage;

  /// Carte 7 : combats avec ses indicateurs, tours joués, usage par item, dernier équipement.
  final int usageCombats, usageTours;
  final List<UsageCle> items;
  final DernierEquipement? dernier;
}

/// Groupe d'un document du jour : combats d'une même sorte, version et composition, ce jour-là.
class GroupeStats {
  GroupeStats._(this.jour, Map m)
    : type = _int(m['type']),
      version = m['version'] as String,
      compo = _list(m['compo']).cast<String>().toList(),
      premier = _int(m['premier']),
      premierId = _id(m['premierId']),
      aiVersion = (m['aiVersion'] as Map?)?.cast<String, Object?>(),
      n = _int(m['n']),
      agg = (
        wins: _int(_map(m['agg'])['wins']),
        draws: _int(_map(m['agg'])['draws']),
        losses: _int(_map(m['agg'])['losses']),
        unknown: _int(_map(m['agg'])['unknown']),
        rated: _int(_map(m['agg'])['rated']),
        score: _double(_map(m['agg'])['score']),
        expected: _double(_map(m['agg'])['expected']),
        variance: _double(_map(m['agg'])['variance']),
      ),
      tranchesN = [for (final v in _list(_map(m['tranches'])['n'])) _int(v)],
      tranchesScore = [
        for (final v in _list(_map(m['tranches'])['score'])) _double(v),
      ],
      tranchesAttendu = [
        for (final v in _list(_map(m['tranches'])['attendu'])) _double(v),
      ],
      defaites = _map(m['defaites']).map((k, v) => MapEntry('$k', _int(v))),
      gaspillage = _pertes(_map(m['gaspillage'])),
      analyses = _int(_map(m['gaspillage'])['analyses']),
      ids = [
        for (final v in _list(_map(m['combats'])['id'])) (v as num?)?.toInt(),
      ],
      dates = [for (final v in _list(_map(m['combats'])['t'])) _int(v)],
      ecarts = [
        for (final v in _list(_map(m['combats'])['ecart']))
          (v as num?)?.toDouble(),
      ],
      rapports = [
        for (final v in _list(_map(m['combats'])['rapport'])) _int(v),
      ],
      poireaux = [
        for (final p in _list(m['poireaux']).cast<Map>()) PoireauJour._(p),
      ];

  /// Jour civil de Paris du document.
  final String jour;

  /// Type Leek Wars (0 solo, 1 fermier, 2 équipe), version (commit ou `inconnue`), noms triés de `us`.
  final int type;
  final String version;
  final List<String> compo;

  /// Premier combat du groupe (date en secondes, id) et sa version d'IA (`commit`, `number`).
  final int premier, premierId;
  final Map<String, Object?>? aiVersion;
  final int n;
  final SommesAgg agg;

  /// Carte 4 : par tranche d'écart de talent, combats au résultat connu, scores réel et attendu sommés.
  final List<int> tranchesN;
  final List<double> tranchesScore, tranchesAttendu;

  /// Carte 5 : `total`, `mortTot`, `mortTard`, `limiteLoin`, `limitePresque`, `sansIndicateurs`.
  final Map<String, int> defaites;

  /// Carte 6, tous les poireaux du combat (coéquipiers compris) ; combats dont le journal est analysé.
  final Pertes gaspillage;
  final int analyses;

  /// Combats du groupe, par date puis id : id (null s'il manque), date, écart (score réel − attendu) × 100 ou null,
  /// rapport (-1 : journal indisponible sur Leek Wars ; 0 : sans rapport ; sinon sa version).
  final List<int?> ids;
  final List<int> dates;
  final List<double?> ecarts;
  final List<int> rapports;

  /// Un par poireau de [compo], dans le même ordre.
  final List<PoireauJour> poireaux;

  PoireauJour? poireau(String nom) =>
      poireaux.where((p) => p.nom == nom).firstOrNull;
}

/// Totaux d'une période : les groupes de ses documents du jour, lus page par page. Chaque document est converti à son
/// arrivée ; le document brut n'est pas gardé.
class StatsPeriode {
  final _jours = <String, List<GroupeStats>>{};

  /// Documents ignorés, par jour : leur schéma, différent de [schemaStatsJours] (app à mettre à jour, ou reprise du
  /// serveur pas encore passée sur ce jour).
  final ignores = <String, Object?>{};

  /// Ajoute (ou remplace) le document d'un jour. Un document d'un autre schéma est ignoré et noté dans [ignores].
  void ajouterJour(Map<String, dynamic> doc) {
    final jour = doc['jour'] as String;
    _jours.remove(jour);
    ignores.remove(jour);
    if (doc['schema'] != schemaStatsJours) {
      ignores[jour] = doc['schema'];
      return;
    }
    _jours[jour] = [
      for (final g in _list(doc['groupes']).cast<Map>()) GroupeStats._(jour, g),
    ];
  }

  /// Retire un jour (document supprimé).
  void retirerJour(String jour) {
    _jours.remove(jour);
    ignores.remove(jour);
  }

  /// Aucun combat compté sur la période.
  bool get vide => _jours.values.every((g) => g.isEmpty);

  /// Groupes retenus par les filtres : sorte (null : solo, fermier et équipe), version (commit, null : toutes), poireau
  /// dans la composition, sinon composition qui croise `parmi` (null : tous).
  List<GroupeStats> groupes({
    required int? type,
    String? leek,
    Set<String>? parmi,
    String? version,
  }) => [
    for (final l in _jours.values)
      for (final g in l)
        if ((type == null || g.type == type) &&
            (version == null || g.version == version) &&
            (leek != null
                ? g.compo.contains(leek)
                : parmi == null || g.compo.any(parmi.contains)))
          g,
  ];

  /// Jours civils des combats `ids` : jours à recalculer après l'analyse de leur journal.
  Set<String> joursDe(Iterable<int> ids) {
    final cherches = ids.toSet();
    return {
      for (final l in _jours.values)
        for (final g in l)
          if (g.ids.any(cherches.contains)) g.jour,
    };
  }
}
