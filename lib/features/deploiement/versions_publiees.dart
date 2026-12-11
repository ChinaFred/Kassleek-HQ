import 'package:material_ui/material_ui.dart';

import '../../core/etats.dart';
import '../../core/icones.dart';
import '../../core/server.dart';
import 'deployer_hq.dart';
import 'en_ligne.dart';
import 'textes.dart';

/// « Versions publiées » (repliable) : `listVersions`, lu à la première ouverture puis à chaque changement de [tick]
/// (fin d'un déploiement, « Actualiser »). « Redéployer… » sur chaque version qui n'est pas en ligne partout.
class BlocVersions extends StatefulWidget {
  const BlocVersions({
    super.key,
    required this.comptes,
    required this.hq,
    required this.onLance,
    required this.tick,
  });
  final List<Map> comptes;
  final bool hq;
  final ValueChanged<String> onLance;
  final int tick;

  @override
  State<BlocVersions> createState() => _BlocVersionsState();
}

class _BlocVersionsState extends State<BlocVersions> {
  final _versions = ValueNotifier<Map?>(null);
  final _erreur = ValueNotifier<String?>(null);
  final _busy = ValueNotifier<bool>(false);
  bool _ouvert = false;

  @override
  void didUpdateWidget(BlocVersions old) {
    super.didUpdateWidget(old);
    if (old.tick != widget.tick && _ouvert) _charger();
  }

  Future<void> _charger() async {
    if (_busy.value) return;
    _busy.value = true;
    _erreur.value = null;
    try {
      _versions.value = await callServer('listVersions') as Map;
    } on ServerException catch (e) {
      _erreur.value = e.message;
    } finally {
      _busy.value = false;
    }
  }

  /// Un build (46.1) se redéploie par son commit : le numéro seul désignerait la publication la plus récente de la 46.
  Future<void> _redeployer(int numero, Map ver) async {
    final build = ver['build'];
    final id = await ouvrirDeployerAvecHq(
      context,
      version: build is num && build > 0 ? null : numero,
      commit: build is num && build > 0 ? ver['commit'] as String? : null,
      comptes: widget.comptes,
    );
    if (id != null) widget.onLance(id);
  }

  String _noms(List ids) {
    final noms = [
      for (final id in ids)
        '${widget.comptes.firstWhere((c) => c['farmerId'] == id, orElse: () => {'name': id})['name']}',
    ];
    return enumeration(noms);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text('Versions publiées', style: theme.textTheme.titleLarge),
      subtitle: const Text(
        'Historique, et redéploiement d\'une version antérieure',
      ),
      onExpansionChanged: (open) {
        _ouvert = open;
        if (open && _versions.value == null) _charger();
      },
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.hq)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(passerEnModeHq, style: theme.textTheme.bodySmall),
          ),
        ValueListenableBuilder(
          valueListenable: _busy,
          builder: (context, busy, _) => ValueListenableBuilder(
            valueListenable: _erreur,
            builder: (context, erreur, _) => ValueListenableBuilder(
              valueListenable: _versions,
              builder: (context, v, _) {
                if (erreur != null) {
                  return EtatErreur(
                    'Versions publiées indisponibles.',
                    detail: erreur,
                    onRetry: _charger,
                  );
                }
                if (v == null) {
                  return const EtatChargement(
                    message: 'Lecture des versions publiées…',
                  );
                }
                final versions = (v['versions'] as List? ?? const [])
                    .cast<Map>();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (busy) const LinearProgressIndicator(),
                    if (v['publicationsErreur'] case final String e)
                      Text(
                        e,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    if (versions.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('Aucune version numérotée publiée.'),
                      ),
                    for (final ver in versions) _ligne(context, ver),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _ligne(BuildContext context, Map ver) {
    final theme = Theme.of(context);
    final enLigne = (ver['comptesEnLigne'] as List? ?? const []);
    final partout =
        widget.comptes.isNotEmpty && enLigne.length >= widget.comptes.length;
    final premiere = depuisSecondes(ver['firstPublishedAt']);
    final derniere = depuisSecondes(ver['lastPublishedAt']);
    final numero = ver['numero'];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      isThreeLine: true,
      title: Text(
        'Version ${numeroVersion(numero, ver['build'])} — ${ver['titre'] ?? ''}',
      ),
      subtitle: Text(
        [
          [
            '${ver['sha7']}',
            if (premiere != null) 'publiée le ${jourHeure(premiere)}',
            if (derniere != null && derniere != premiere)
              'dernière fois le ${jourHeure(derniere)}',
          ].join(' · '),
          originesEnClair(ver['origins'] as List? ?? const []),
          enLigne.isEmpty
              ? 'En ligne nulle part'
              : partout
              ? 'En ligne sur tous les comptes'
              : 'En ligne sur ${_noms(enLigne)}',
        ].join('\n'),
        style: theme.textTheme.bodySmall,
      ),
      trailing: partout || numero is! num
          ? null
          : TextButton.icon(
              onPressed: widget.hq
                  ? () => _redeployer(numero.toInt(), ver)
                  : null,
              icon: const Icon(HqIcons.redeployer),
              label: const Text('Redéployer…'),
            ),
    );
  }
}
