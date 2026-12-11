import 'package:material_ui/material_ui.dart';

import '../../core/icones.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import 'deployer_hq.dart';
import 'journal.dart';
import 'textes.dart';

/// Phrase affichée quand une action passe par `startDeploy`, qui n'est permis qu'en mode `hq` (`startGate`).
const passerEnModeHq =
    'Le retour arrière passe par HQ : passe en mode HQ dans « Réglages du déploiement », en bas de l\'écran.';

/// « En ligne » : ce qui tourne sur chaque compte (`deployStatus.comptes`, toutes origines, quel que soit le mode), et le
/// contrôle à la demande contre le site (`checkOnline`, 30 par jour : jamais lancé seul).
class BlocEnLigne extends StatefulWidget {
  const BlocEnLigne({
    super.key,
    required this.comptes,
    required this.hq,
    required this.publicationsErreur,
    required this.onLance,
  });
  final List<Map> comptes;
  final bool hq;
  final String? publicationsErreur;
  final ValueChanged<String> onLance;

  @override
  State<BlocEnLigne> createState() => _BlocEnLigneState();
}

class _BlocEnLigneState extends State<BlocEnLigne> {
  /// Résultat de `checkOnline`, par `farmerId`.
  final _verif = ValueNotifier<Map<int, Map>?>(null);
  final _busy = ValueNotifier<bool>(false);
  final _erreur = ValueNotifier<String?>(null);

  Future<void> _verifier() async {
    _busy.value = true;
    _erreur.value = null;
    try {
      final r = await callServer(
        'checkOnline',
        null,
        const Duration(seconds: 130),
      ) as Map;
      _verif.value = {
        for (final c in (r['comptes'] as List? ?? const []))
          if (c is Map && c['farmerId'] is num)
            (c['farmerId'] as num).toInt(): c,
      };
    } on ServerException catch (e) {
      _erreur.value = e.message;
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return ValueListenableBuilder(
      valueListenable: _verif,
      builder: (context, verif, _) {
        // Un écart vu sur le site s'affiche d'emblée, comme un écart entre comptes.
        final siteConforme =
            verif == null || verif.values.every((v) => v['etat'] == 'conforme');
        final resume = siteConforme ? resumeEnLigne(widget.comptes) : null;
        final cartes = [
          for (final c in widget.comptes)
            _CarteCompte(
              c,
              tous: widget.comptes,
              hq: widget.hq,
              verif: verif?[(c['farmerId'] as num?)?.toInt()],
              onLance: widget.onLance,
            ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('En ligne', style: theme.textTheme.titleLarge),
            if (widget.publicationsErreur case final String e)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, size: 16, color: muted),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        e,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (widget.comptes.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Aucun compte Leek Wars : ajoute-en un dans Équipe.',
                ),
              )
            else if (resume != null)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(resume, style: theme.textTheme.titleMedium),
                subtitle: Text(
                  [
                    if (widget.comptes.first['sha7'] case final String s) s,
                    if (widget.comptes.first['titre'] case final String t
                        when t.isNotEmpty)
                      t,
                  ].join(' — '),
                ),
                children: cartes,
              )
            else
              ...cartes,
            const SizedBox(height: 8),
            ValueListenableBuilder(
              valueListenable: _busy,
              builder: (context, busy, _) => Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: busy || widget.comptes.isEmpty ? null : _verifier,
                  icon: busy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(HqIcons.verifierEnLigne),
                  label: Text(
                    busy
                        ? 'Lecture de DEPLOYED.ts sur chaque compte…'
                        : 'Vérifier sur Leek Wars',
                  ),
                ),
              ),
            ),
            ValueListenableBuilder(
              valueListenable: _erreur,
              builder: (context, e, _) => e == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: SelectableText(
                        'Vérification impossible : $e',
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

/// Un compte : version, titre, mise en ligne (date, origine, auteur), retour arrière, déploiement HQ inachevé, contrôle du site.
class _CarteCompte extends StatelessWidget {
  const _CarteCompte(
    this.c, {
    required this.tous,
    required this.hq,
    required this.verif,
    required this.onLance,
  });
  final Map c;
  final List<Map> tous;
  final bool hq;
  final Map? verif;
  final ValueChanged<String> onLance;

  Future<void> _relancer(BuildContext context, int numero) async {
    final id = await ouvrirDeployerAvecHq(
      context,
      version: numero,
      comptes: tous,
      coches: {(c['farmerId'] as num).toInt()},
    );
    if (id != null) onLance(id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final dep = c['deploiementHq'] as Map?;
    final runUrl = c['runUrl'];
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${c['name']}',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (verif case final Map v)
                  Flexible(
                    child: Pastille(
                      libelleConformite(v),
                      color: switch (v['etat']) {
                        'conforme' => lw.winText,
                        'ecart' => lw.lossText,
                        _ => muted,
                      },
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: titreEnLigne(c),
                    style: theme.textTheme.titleMedium,
                  ),
                  if (c['numero'] is num && c['sha7'] is String)
                    TextSpan(
                      text: '  ${c['sha7']}',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                ],
              ),
            ),
            if (c['titre'] case final String t when t.isNotEmpty) Text(t),
            if (c['commit'] != null)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      miseEnLigne(c),
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
                  if (runUrl is String)
                    IconButton(
                      tooltip: 'Voir le run sur GitHub',
                      visualDensity: VisualDensity.compact,
                      iconSize: 18,
                      icon: const Icon(HqIcons.voirSurGithub),
                      onPressed: () => ouvrirGithub(context, runUrl),
                    ),
                ],
              ),
            if (c['rollbackOf'] case final num m)
              Text(
                'retour depuis la version $m',
                style: theme.textTheme.bodySmall?.copyWith(color: lw.gold),
              ),
            if (dep != null)
              _DeploiementHqInacheve(dep, hq: hq, relancer: _relancer),
          ],
        ),
      ),
    );
  }
}

/// Dernier déploiement par HQ du compte, s'il n'a pas fini `ok` : état, erreur, et « Relancer » (même version, ce compte).
class _DeploiementHqInacheve extends StatelessWidget {
  const _DeploiementHqInacheve(
    this.dep, {
    required this.hq,
    required this.relancer,
  });
  final Map dep;
  final bool hq;
  final Future<void> Function(BuildContext, int) relancer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final etat = '${dep['etat']}';
    final enCours = etat == 'en cours' || etat == 'en attente';
    final numero = dep['numero'];
    final createdAt = dep['createdAt'];
    final couleur = couleurEtat(context, etat);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Pastille(etat, color: couleur),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  [
                    'Déploiement par HQ${numero is num ? ' de la version ${numeroVersion(numero, dep['build'])}' : ''}',
                    if (createdAt is num && createdAt > 0)
                      'le ${jourHeure(DateTime.fromMillisecondsSinceEpoch(createdAt.toInt()))}',
                  ].join(' '),
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
          if (dep['erreur'] case final String e)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: SelectableText(
                e,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          if (!enCours && numero is num)
            hq
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => relancer(context, numero.toInt()),
                      icon: const Icon(HqIcons.redeployer),
                      label: const Text('Relancer'),
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      passerEnModeHq,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
        ],
      ),
    );
  }
}
