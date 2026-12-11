/// Textes de l'écran Déploiement calculés sans Flutter ni Firebase : résumé de ce qui est en ligne, origine d'une mise en
/// ligne, contrôle du site, confirmation d'un redéploiement, message de fin. Testés par `test/deploiement_textes_test.dart`.
library;

String _deux(int n) => n.toString().padLeft(2, '0');

/// « JJ/MM à HH:MM » en heure locale.
String jourHeure(DateTime d) {
  final l = d.toLocal();
  return '${_deux(l.day)}/${_deux(l.month)} à ${_deux(l.hour)}:${_deux(l.minute)}';
}

/// Instant d'un nombre de secondes depuis 1970 (`publishedAt` des publications), null s'il manque.
DateTime? depuisSecondes(Object? s) =>
    s is num ? DateTime.fromMillisecondsSinceEpoch((s * 1000).round()) : null;

/// Numéro lisible : « 46 », ou « 46.1 » pour un build (profils ou répliques changés, même logique) ; null sans numéro.
String? numeroVersion(Object? number, [Object? build]) => number is num
    ? (build is num && build > 0
          ? '${number.toInt()}.${build.toInt()}'
          : '${number.toInt()}')
    : null;

/// « version N (commit) » (« version 46.1 (…) » pour un build) quand la publication est numérotée, sinon le commit court.
String libelleVersion(Object? number, Object? sha, [Object? build]) =>
    number is num ? 'version ${numeroVersion(number, build)} ($sha)' : '$sha';

/// En-tête d'un compte : « Version N » (ou N.b), sinon « Commit abc1234 », sinon « Aucune version connue ».
String titreEnLigne(Map c) => switch ((c['numero'], c['sha7'])) {
  (final num n, _) => 'Version ${numeroVersion(n, c['build'])}',
  (_, final String sha) => 'Commit $sha',
  _ => 'Aucune version connue',
};

/// Numéros de tickets d'une publication.
List<int> _tickets(Map c) => [
  for (final t in (c['tickets'] as List? ?? const []))
    if (t is num) t.toInt(),
];

/// Origine d'une mise en ligne, en clair : « par HQ », « par le workflow GitHub », « par le ticket #12 »…
String origineEnClair(Map c) {
  final tickets = _tickets(c);
  return switch (c['origin']) {
    'hq' => 'par HQ',
    'workflow' => 'par le workflow GitHub',
    'ticket' when tickets.length == 1 => 'par le ticket #${tickets.first}',
    'ticket' when tickets.length > 1 =>
      'par les tickets ${tickets.map((t) => '#$t').join(', ')}',
    'ticket' => 'par un ticket automatique',
    'local' => 'par un déploiement local',
    _ => 'origine inconnue',
  };
}

/// Origines d'une version publiée (`listVersions`) : « Mise en ligne par HQ et par le workflow GitHub ».
String originesEnClair(List origins) {
  final mots = {
    for (final o in origins)
      switch (o) {
        'ticket' => 'par un ticket automatique',
        'hq' || 'workflow' || 'local' => origineEnClair({'origin': o}),
        _ => 'par une origine inconnue',
      },
  }.toList();
  if (mots.isEmpty) return 'Origine inconnue';
  return 'Mise en ligne ${enumeration(mots)}';
}

/// « mise en ligne le 10/12 à 14:32 par HQ (auteur) » ; l'auteur d'un ticket automatique n'ajoute rien au numéro du ticket.
String miseEnLigne(Map c) {
  final d = depuisSecondes(c['publishedAt']);
  final actor = c['actor'];
  return [
    d == null
        ? 'mise en ligne à une date inconnue'
        : 'mise en ligne le ${jourHeure(d)}',
    origineEnClair(c),
    if (actor is String && actor.isNotEmpty && c['origin'] != 'ticket')
      '($actor)',
  ].join(' ');
}

/// Clé de la version d'un compte (numéro, sinon commit) ; null si rien n'est connu.
String? _cle(Map c) => switch ((c['numero'], c['commit'])) {
  (final num n, _) => 'n${numeroVersion(n, c['build'])}',
  (_, final String commit) => 'c$commit',
  _ => null,
};

/// Une ligne qui résume les comptes s'ils portent tous la même version connue, sans déploiement HQ inachevé : « Version 43
/// sur 3 comptes ». Null s'il y a un écart, un compte sans version, un déploiement HQ à signaler, ou moins de deux comptes :
/// le détail s'affiche alors d'emblée.
String? resumeEnLigne(List<Map> comptes) {
  if (comptes.length < 2) return null;
  final cles = comptes.map(_cle).toSet();
  if (cles.length != 1 || cles.first == null) return null;
  if (comptes.any((c) => c['deploiementHq'] != null)) return null;
  return '${titreEnLigne(comptes.first)} sur ${comptes.length} comptes';
}

/// Pastille du contrôle du site (`checkOnline`) pour un compte : « conforme », « écart : le site annonce la version M »,
/// « illisible : raison ».
String libelleConformite(Map v) {
  final enCours = v['deploiementEnCours'] == true
      ? ' (déploiement en cours)'
      : '';
  return switch ((v['etat'], v['annonce'])) {
    ('conforme', _) => 'conforme',
    ('ecart', final Map a) =>
      'écart : le site annonce la ${libelleVersion(a['numero'], a['commit'], a['build'])}$enCours',
    ('ecart', _) => 'écart : le site n\'annonce aucune version$enCours',
    _ => 'illisible : ${v['erreur'] ?? 'raison inconnue'}$enCours',
  };
}

/// « A », « A et B », « A, B et C ».
String enumeration(List<String> noms) => switch (noms.length) {
  0 => '',
  1 => noms.first,
  _ => '${noms.sublist(0, noms.length - 1).join(', ')} et ${noms.last}',
};

/// Confirmation d'un redéploiement de la version [numero] : `comptes` porte, par compte visé, son nom (`nom`) et ce qui
/// y est en ligne (`enLigne: {numero, commit}` ou null), comme dans la réponse de `previewDeploy`.
String texteConfirmationRedeploiement(int numero, List<Map> comptes) {
  String avant(Map c) => switch (c['enLigne']) {
    {'numero': final num n} => 'la version $n',
    {'commit': final String sha} => 'le commit $sha',
    _ => 'une version inconnue',
  };
  final parAvant = <String, List<String>>{};
  for (final c in comptes) {
    (parAvant[avant(c)] ??= []).add('${c['nom']}');
  }
  final remplace = parAvant.length == 1
      ? '${parAvant.keys.first} par la version $numero sur ${enumeration(parAvant.values.first)}'
      : '${enumeration([for (final e in parAvant.entries) '${e.key} sur ${enumeration(e.value)}'])} par la version $numero';
  return 'Tu remplaces $remplace. Les IA plus récentes absentes de cette version restent sur Leek Wars.';
}

/// Fin d'un déploiement par HQ (`deployments/{id}`) : « Version N en ligne sur k comptes. », plus les comptes en échec.
/// Null tant qu'un compte n'a pas fini.
String? messageFin(Map d) {
  final comptes = [
    for (final c in ((d['comptes'] as Map?) ?? const {}).values)
      if (c is Map) c,
  ];
  if (comptes.any(
    (c) => c['etat'] == 'en attente' || c['etat'] == 'en cours',
  )) {
    return null;
  }
  final ok = comptes.where((c) => c['etat'] == 'ok').length;
  final echecs = [
    for (final c in comptes)
      if (c['etat'] != 'ok') '${c['nom']}',
  ];
  final version = d['numero'] is num
      ? 'Version ${numeroVersion(d['numero'], d['build'])}'
      : 'Commit ${d['sha7']}';
  return [
    '$version en ligne sur $ok compte${ok > 1 ? 's' : ''}.',
    if (echecs.isNotEmpty) 'Échec sur ${enumeration(echecs)}.',
  ].join(' ');
}
