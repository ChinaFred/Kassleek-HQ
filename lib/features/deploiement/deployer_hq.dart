import 'package:material_ui/material_ui.dart';

import '../reglages/menu_compte.dart';
import '../../core/etats.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import 'journal.dart';
import 'textes.dart';

/// Ouvre l'aperçu puis le lancement d'un déploiement par HQ : le commit [commit] (tête de branche) sur tous les comptes,
/// ou la version publiée [version] sur les comptes cochés parmi [comptes] (`deployStatus.comptes`), [coches] par défaut
/// (tous si null). Rend l'id du déploiement lancé, ou null.
Future<String?> ouvrirDeployerAvecHq(
  BuildContext context, {
  String? commit,
  int? version,
  List<Map> comptes = const [],
  Set<int>? coches,
}) => Navigator.of(context).push<String>(
  MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => DeployerAvecHq(
      commit: commit,
      version: version,
      comptes: comptes,
      coches: coches,
    ),
  ),
);

/// « Déployer avec HQ » : aperçu du commit de tête, confirmation, puis `startDeploy`. Grisé pendant un déploiement.
class BoutonHq extends StatelessWidget {
  const BoutonHq(this.s, {super.key, required this.onLance});
  final Map s;
  final ValueChanged<String> onLance;

  Future<void> _go(BuildContext context) async {
    final id = await ouvrirDeployerAvecHq(
      context,
      commit: '${s['head']['commit']}',
    );
    if (id != null) onLance(id);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: deploiements().snapshots(),
    builder: (context, snap) {
      if (snap.hasError) debugPrint('Déploiements illisibles : ${snap.error}');
      final running =
          recents(snap.data, 1).firstOrNull?.data()['etat'] == 'en cours';
      // Journal illisible : le bouton reste actif, le serveur refuse de toute façon un second déploiement.
      final pret = snap.hasData || snap.hasError;
      return FilledButton.icon(
        onPressed: running || !pret ? null : () => _go(context),
        icon: const Icon(Icons.rocket_launch),
        label: Text(running ? 'Déploiement en cours…' : 'Déployer avec HQ'),
      );
    },
  );
}

/// Aperçu à blanc du déploiement par HQ (ADR-003, étape 1) : pour chaque compte, ce qui serait créé, mis à jour,
/// inchangé, mis à la corbeille (si demandé) ou gardé. `previewDeploy` n'écrit ni sur Leek Wars ni dans le dépôt d'IA.
class ApercuDeploiement extends StatefulWidget {
  const ApercuDeploiement({super.key});

  @override
  State<ApercuDeploiement> createState() => _ApercuDeploiementState();
}

class _ApercuDeploiementState extends State<ApercuDeploiement> {
  final _result = ValueNotifier<Map?>(null);
  final _error = ValueNotifier<String?>(null);
  final _busy = ValueNotifier<bool>(false);

  Future<void> _preview() async {
    _busy.value = true;
    _error.value = null;
    try {
      // La Function lit chaque IA de chaque compte, au débit de Leek Wars : jusqu'à 5 minutes.
      _result.value = await callServer(
        'previewDeploy',
        null,
        const Duration(seconds: 310),
      ) as Map;
    } on ServerException catch (e) {
      _error.value = e.message;
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _busy,
    builder: (context, busy, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          onPressed: busy ? null : _preview,
          icon: const Icon(Icons.preview),
          label: const Text('Aperçu du déploiement (sans écriture)'),
        ),
        if (busy)
          const EtatChargement(
            message: 'Lecture du dépôt et des IA de chaque compte… (jusqu\'à 5 minutes)',
          )
        else
          ValueListenableBuilder(
            valueListenable: _error,
            builder: (context, error, _) => error != null
                ? EtatErreur(
                    'Aperçu du déploiement indisponible.',
                    detail: error,
                    onRetry: _preview,
                  )
                : ValueListenableBuilder(
                    valueListenable: _result,
                    builder: (context, r, _) => r == null
                        ? const SizedBox.shrink()
                        : _Apercu(r, corbeille: r['retour'] != true),
                  ),
          ),
      ],
    ),
  );
}

/// Aperçu rendu par `previewDeploy`. [corbeille] : la corbeille est proposée (sinon les IA seulement sur le site sont
/// simplement gardées : retour arrière, redéploiement d'une version).
class _Apercu extends StatelessWidget {
  const _Apercu(this.r, {required this.corbeille});
  final Map r;
  final bool corbeille;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final checks = r['checks'] as Map;
    final (label, color) = _checks(context, '${checks['etat']}');
    final refus =
        r['refus'] as String? ??
        r['refusControles'] as String? ??
        (r['deployable'] != true
            ? 'Checks GitHub pas au vert : HQ refuserait ce commit.'
            : null);
    final comptes = r['comptes'] as List;
    final noms = [
      for (final k in ['echecs', 'enCours'])
        if ((checks[k] as List? ?? const []).isNotEmpty)
          '${k == 'echecs' ? 'en échec' : 'en cours'} : ${(checks[k] as List).join(', ')}',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Aperçu de ${libelleVersion(r['numero'], r['sha7'], r['build'])} — ${r['titre'] ?? r['sujet']}',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Pastille(label, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  [
                    '${checks['total']} check(s)',
                    if (checks['de'] case final String de)
                      'repris de $de (les commits suivants ne changent que des données)',
                    ...noms,
                    if (checks['message'] case final String m) m,
                  ].join(' · '),
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
          if (r['retour'] == true)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Retour arrière${r['versionRemplacee'] is num ? ' depuis la version ${r['versionRemplacee']}' : ''} : '
                'aucune IA n\'est mise à la corbeille.',
              ),
            ),
          if (r['publicationsErreur'] case final String e)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                e,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          if (refus != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber, color: scheme.error, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(refus, style: TextStyle(color: scheme.error)),
                  ),
                ],
              ),
            ),
          if (r['refus'] == null && comptes.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Aucun compte Leek Wars : ajoute-en un dans Équipe.'),
            ),
          for (final c in comptes) _Compte(c as Map, corbeille: corbeille),
        ],
      ),
    );
  }

  static (String, Color) _checks(BuildContext context, String etat) {
    final lw = LwColors.of(context);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return switch (etat) {
      'vert' => ('checks au vert', lw.winText),
      'rouge' => ('checks en échec', lw.lossText),
      'en_cours' => ('checks en cours', lw.gold),
      'aucun' => ('aucun check', muted),
      _ => ('checks illisibles', muted),
    };
  }
}

class _Compte extends StatelessWidget {
  const _Compte(this.c, {required this.corbeille});
  final Map c;
  final bool corbeille;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final erreur = c['erreur'] as String?;
    List<String> liste(String k) =>
        (c[k] as List? ?? const []).map((e) => '$e').toList();
    final creerDossiers = liste('creerDossiers');
    final creer = liste('creer');
    final maj = liste('maj');
    final siteSeulement = [
      ...liste('siteSeulement'),
      for (final d in liste('dossiersSiteSeulement')) '$d/',
    ];
    final trash = c['corbeille'] as Map?;
    final erreurCorbeille = !corbeille
        ? null
        : trash == null
        ? 'Corbeille non calculée par le serveur.'
        : trash['erreur'] as String?;
    // Corbeille non proposée, ou non calculée : les IA seulement sur le site sont listées comme gardées.
    final sansCorbeille = !corbeille || erreurCorbeille != null;
    final refusCorbeille = trash?['refus'] as String?;
    final aCorbeille = cheminsCorbeille(trash);
    final gardees = [
      for (final g in (trash?['gardees'] as List? ?? const []))
        '${g['path']} — ${(g['poireaux'] as List? ?? const []).isNotEmpty ? 'utilisée par ${(g['poireaux'] as List).join(', ')}' : 'importée par ${(g['importeePar'] as List? ?? const []).join(', ')}'}',
      for (final d in (trash?['dossiersGardes'] as List? ?? const []))
        '$d/ — contient encore une IA gardée',
    ];
    final enLigne = c['enLigne'] as Map?;
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${c['nom']}', style: theme.textTheme.titleSmall),
            if (c.containsKey('enLigne'))
              Text(
                [
                  enLigne == null
                      ? 'En ligne : version inconnue'
                      : 'En ligne : ${libelleVersion(enLigne['numero'], enLigne['commit'], enLigne['build'])}',
                  if (c['versionRemplacee'] is num) 'remplacée',
                ].join(' · '),
                style: theme.textTheme.bodySmall,
              ),
            if (erreur != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SelectableText(
                  erreur,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              )
            else ...[
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  Pastille('${creerDossiers.length} dossier(s) à créer'),
                  Pastille('${creer.length} IA à créer'),
                  Pastille('${maj.length} à mettre à jour'),
                  Pastille('${c['inchangees']} inchangée(s)'),
                  if (!sansCorbeille) ...[
                    Pastille('${aCorbeille.length} à la corbeille si demandé'),
                    Pastille('${gardees.length} gardée(s)'),
                  ] else
                    Pastille('${siteSeulement.length} seulement sur le site'),
                ],
              ),
              ListeChemins('Dossiers à créer', creerDossiers),
              ListeChemins('IA à créer', creer),
              ListeChemins('IA à mettre à jour', maj),
              if (sansCorbeille) ...[
                if (erreurCorbeille != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: SelectableText(
                      erreurCorbeille,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ListeChemins(
                  'Présentes seulement sur le site (gardées)',
                  siteSeulement,
                ),
              ] else ...[
                if (refusCorbeille != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: SelectableText(
                      refusCorbeille,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ListeChemins(
                  'À mettre à la corbeille (si demandé)',
                  aCorbeille,
                ),
                ListeChemins(
                  'Gardées (jouées par un poireau ou importées)',
                  gardees,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// IA puis dossiers (suffixe `/`) qu'un compte mettrait à la corbeille, dans l'ordre du serveur.
List<String> cheminsCorbeille(Map? corbeille) => [
  for (final p in (corbeille?['ia'] as List? ?? const [])) '$p',
  for (final d in (corbeille?['dossiers'] as List? ?? const [])) '$d/',
];

/// Liste repliable de chemins ; rien si elle est vide.
class ListeChemins extends StatelessWidget {
  const ListeChemins(this.titre, this.chemins, {super.key});
  final String titre;
  final List<String> chemins;

  @override
  Widget build(BuildContext context) {
    if (chemins.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: Text(
        '$titre (${chemins.length})',
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      children: [SelectableText(chemins.join('\n'))],
    );
  }
}

/// Aperçu à blanc, puis confirmation et lancement. Deux cas : le [commit] de tête sur tous les comptes (corbeille
/// proposée), ou la [version] publiée sur les comptes cochés (jamais de corbeille). Rend l'id du déploiement lancé.
class DeployerAvecHq extends StatefulWidget {
  const DeployerAvecHq({
    super.key,
    this.commit,
    this.version,
    this.comptes = const [],
    this.coches,
  }) : assert((commit == null) != (version == null));
  final String? commit;
  final int? version;
  final List<Map> comptes;
  final Set<int>? coches;

  @override
  State<DeployerAvecHq> createState() => _DeployerAvecHqState();
}

class _DeployerAvecHqState extends State<DeployerAvecHq> {
  final _result = ValueNotifier<Map?>(null);
  final _error = ValueNotifier<String?>(null);
  final _busy = ValueNotifier<bool>(false);

  /// Case « Mettre à la corbeille… », décochée par défaut.
  final _supprimer = ValueNotifier<bool>(false);

  /// Comptes cochés (redéploiement d'une version).
  late final _choisis = ValueNotifier<Set<int>>(
    widget.coches ??
        {
          for (final c in widget.comptes)
            if (c['farmerId'] is num) (c['farmerId'] as num).toInt(),
        },
  );

  int? get _version => widget.version;

  List<int> get _choisisTries => [..._choisis.value]..sort();

  /// IA et dossiers que la corbeille mettrait, tous comptes confondus (comptes refusés par le plafond exclus).
  static ({int ia, int dossiers}) _aCorbeille(Map r) {
    var ia = 0;
    var dossiers = 0;
    for (final c in r['comptes'] as List) {
      final t = (c as Map)['corbeille'];
      if (t is! Map || t['erreur'] != null || t['refus'] != null) continue;
      ia += (t['ia'] as List? ?? const []).length;
      dossiers += (t['dossiers'] as List? ?? const []).length;
    }
    return (ia: ia, dossiers: dossiers);
  }

  /// Chemins confirmés, par compte (`farmerId`) : ceux que la seconde confirmation affiche. Le serveur ne supprime
  /// que ceux-là, et seulement s'il les retrouve en refaisant la liste.
  static Map<String, List<String>> _confirmes(Map r) => {
    for (final c in r['comptes'] as List)
      if ((c as Map)['corbeille'] case final Map t)
        if (t['erreur'] == null && t['refus'] == null)
          '${c['farmerId']}': [
            for (final p in (t['ia'] as List? ?? const [])) '$p',
            for (final d in (t['dossiers'] as List? ?? const [])) '$d',
          ],
  };

  /// L'aperçu affiché porte-t-il exactement les comptes cochés ?
  bool _apercuAJour(Map r) {
    if (_version == null) return true;
    final cibles = {
      for (final f in (r['comptesCibles'] as List? ?? const []))
        if (f is num) f.toInt(),
    };
    return cibles.length == _choisis.value.length &&
        cibles.containsAll(_choisis.value);
  }

  /// Seconde confirmation : chemins mis à la corbeille, compte par compte.
  Future<bool> _confirmerCorbeille(Map r) async {
    final theme = Theme.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mettre à la corbeille ?'),
        content: SizedBox(
          width: 520,
          child: ListView(
            shrinkWrap: true,
            children: [
              const Text(
                'Après les écritures, ces IA et dossiers absents du dépôt partent à la corbeille de Leek Wars. '
                'Les IA jouées par un poireau, les IA qu\'elles incluent ou importent, _oldLeekScript et les dossiers non vides sont gardés. '
                'HQ refait la liste au moment d\'écrire et ne supprime que les chemins affichés ici.',
              ),
              for (final c in r['comptes'] as List)
                if ((c as Map)['corbeille'] case final Map t) ...[
                  const SizedBox(height: 12),
                  Text('${c['nom']}', style: theme.textTheme.titleSmall),
                  if (t['erreur'] ?? t['refus'] case final String e)
                    Text(
                      '$e Rien n\'y est supprimé.',
                      style: TextStyle(color: theme.colorScheme.error),
                    )
                  else if (cheminsCorbeille(t).isEmpty)
                    const Text('Rien à mettre à la corbeille.')
                  else
                    SelectableText(cheminsCorbeille(t).join('\n')),
                ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.error,
              foregroundColor: theme.colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Déployer et mettre à la corbeille'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  @override
  void initState() {
    super.initState();
    _preview();
  }

  Future<void> _preview() async {
    _error.value = null;
    _result.value = null;
    if (_version != null && _choisis.value.isEmpty) {
      _error.value = 'Coche au moins un compte.';
      return;
    }
    try {
      _result.value = await callServer(
        'previewDeploy',
        _version != null
            ? {'version': _version, 'comptes': _choisisTries}
            : {'commit': widget.commit},
        const Duration(seconds: 310),
      ) as Map;
    } on ServerException catch (e) {
      _error.value = e.message;
    }
  }

  static const _avertissementCombats =
      'Pendant l\'écriture d\'un compte, HQ n\'y lance aucun combat ; '
      'un combat lancé ailleurs (site, autre outil) peut jouer un code mélangé.';

  Future<void> _deploy(Map r) async {
    final version = _version;
    final comptes = (r['comptes'] as List).cast<Map>();
    final supprimer =
        version == null &&
        r['retour'] != true &&
        _supprimer.value &&
        _aCorbeille(r).ia + _aCorbeille(r).dossiers > 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          version != null
              ? 'Redéployer la version $version ?'
              : 'Déployer avec HQ ?',
        ),
        content: Text(
          version != null
              ? '${texteConfirmationRedeploiement(version, comptes)}\n\n$_avertissementCombats'
              : 'Le commit ${r['sha7']} — ${r['titre'] ?? r['sujet']} sera écrit sur ${comptes.length} compte(s), un compte à la fois. '
                    '${supprimer ? 'Les IA absentes du dépôt sont ensuite mises à la corbeille (liste à confirmer à l\'étape suivante).' : 'Aucune IA n\'est supprimée.'} '
                    '$_avertissementCombats',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(version != null ? 'Redéployer' : 'Déployer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (supprimer && !await _confirmerCorbeille(r)) return;
    _busy.value = true;
    try {
      // Le serveur relit le commit et son code pour numéroter la version : jusqu'à 5 minutes.
      final res = await callServer(
        'startDeploy',
        version != null
            ? {'version': version, 'comptes': _choisisTries, 'supprimer': false}
            : {
                'commit': r['commit'],
                'supprimer': supprimer,
                if (supprimer) 'corbeille': _confirmes(r),
              },
        const Duration(seconds: 310),
      ) as Map;
      if (mounted) Navigator.of(context).pop('${res['id']}');
    } on ServerException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Déploiement refusé : $e')));
      }
    } finally {
      _busy.value = false;
    }
  }

  /// Cases par compte (redéploiement d'une version) ; un changement demande un nouvel aperçu.
  Widget _cases(Map? r) => ValueListenableBuilder(
    valueListenable: _choisis,
    builder: (context, choisis, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Comptes', style: Theme.of(context).textTheme.titleMedium),
        for (final c in widget.comptes)
          if (c['farmerId'] case final num f)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: choisis.contains(f.toInt()),
              onChanged: (v) => _choisis.value = {
                ...choisis.where((x) => x != f.toInt()),
                if (v == true) f.toInt(),
              },
              title: Text('${c['name']}'),
              subtitle: Text('En ligne : ${titreEnLigne(c)}'),
            ),
        if (r != null && !_apercuAJour(r))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: OutlinedButton.icon(
              onPressed: choisis.isEmpty ? null : _preview,
              icon: const Icon(Icons.preview),
              label: const Text('Refaire l\'aperçu pour ces comptes'),
            ),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        _version != null
            ? 'Redéployer la version $_version'
            : 'Déployer avec HQ',
      ),
      actions: const [MenuCompte()],
    ),
    body: ValueListenableBuilder(
      valueListenable: _error,
      builder: (context, error, _) => error != null
          ? ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_version != null) _cases(null),
                EtatErreur(
                  'Aperçu du déploiement indisponible.',
                  detail: error,
                  onRetry: _preview,
                ),
              ],
            )
          : ValueListenableBuilder(
              valueListenable: _result,
              builder: (context, r, _) {
                if (r == null) {
                  return const EtatChargement(
                    message: 'Aperçu : lecture du dépôt et des IA de chaque compte… (jusqu\'à 5 minutes)',
                  );
                }
                final deployable =
                    r['refus'] == null &&
                    r['refusControles'] == null &&
                    r['deployable'] == true &&
                    (r['comptes'] as List).isNotEmpty;
                final corbeille = _aCorbeille(r);
                final avecCorbeille = _version == null && r['retour'] != true;
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_version != null) _cases(r),
                    _Apercu(r, corbeille: avecCorbeille),
                    const SizedBox(height: 16),
                    if (avecCorbeille && corbeille.ia + corbeille.dossiers > 0)
                      ValueListenableBuilder(
                        valueListenable: _supprimer,
                        builder: (_, supprimer, _) => CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: supprimer,
                          onChanged: (v) => _supprimer.value = v ?? false,
                          title: Text(
                            'Mettre à la corbeille les ${corbeille.ia} IA absentes du dépôt',
                          ),
                          subtitle: Text(
                            '${corbeille.dossiers} dossier(s) vidé(s) aussi, sur tous tes comptes. '
                            'Les IA jouées par un poireau, ce qu\'elles importent et _oldLeekScript sont gardés. Une seconde confirmation liste les chemins.',
                          ),
                        ),
                      ),
                    ValueListenableBuilder(
                      valueListenable: _choisis,
                      builder: (_, _, _) => ValueListenableBuilder(
                        valueListenable: _busy,
                        builder: (_, busy, _) => FilledButton.icon(
                          onPressed: busy || !deployable || !_apercuAJour(r)
                              ? null
                              : () => _deploy(r),
                          icon: const Icon(Icons.rocket_launch),
                          label: Text(
                            busy
                                ? 'Lancement…'
                                : _version != null
                                ? 'Redéployer la version $_version'
                                : 'Déployer ce commit',
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
    ),
  );
}
