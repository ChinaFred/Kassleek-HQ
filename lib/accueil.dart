import 'core/icones.dart';

import 'package:material_ui/material_ui.dart';

import 'core/server.dart';
import 'core/theme.dart';
import 'core/update/release.dart';
import 'features/combats/combats_page.dart';
import 'features/deploiement/deploiement_page.dart';
import 'features/equipe/comptes_page.dart';
import 'features/stats/stats_page.dart';

/// Coquille de l'app : quatre onglets, barre en bas sur téléphone, rail à gauche au-delà de 840 px.
/// Un onglet n'est construit qu'à sa première visite (pas d'appel serveur pour un onglet jamais ouvert),
/// puis garde son état. Chaque onglet a sa propre pile de pages : une page ouverte depuis un onglet (fiche d'un
/// poireau, analyse…) s'affiche sous le menu, qui reste visible partout. Retour : la page de l'onglet d'abord ;
/// toucher l'onglet déjà choisi revient à sa première page.
class Accueil extends StatefulWidget {
  const Accueil({super.key});

  @override
  State<Accueil> createState() => _AccueilState();
}

class _AccueilState extends State<Accueil> {
  final _index = ValueNotifier<int>(0);
  final _visited = <int>{0};
  final _navs = [for (var i = 0; i < 4; i++) GlobalKey<NavigatorState>()];

  /// Garde l'état des onglets quand la disposition passe de la barre au rail.
  final _stackKey = GlobalKey();

  static const _destinations = [
    (Icons.groups_outlined, Icons.groups, 'Équipe'),
    (Icons.sports_kabaddi_outlined, Icons.sports_kabaddi, 'Combats'),
    (HqIcons.ongletStatsContour, HqIcons.ongletStats, 'Stats'),
    (Icons.rocket_launch_outlined, Icons.rocket_launch, 'Déploiement'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) startUpdateChecks(context);
    });
    // Leek Wars ne prévient pas des changements faits sur le site : relecture des comptes pas lus depuis 5 min.
    callServer('syncIfStale').catchError((Object e) {
      debugPrint('Relecture des comptes impossible : $e');
      return null;
    });
  }

  @override
  void dispose() {
    _index.dispose();
    super.dispose();
  }

  Widget _page(int i) => switch (i) {
    0 => const ComptesPage(),
    1 => const CombatsPage(),
    2 => const StatsPage(),
    _ => const DeploiementPage(),
  };

  void _select(int i) {
    if (i == _index.value) {
      _navs[i].currentState?.popUntil((r) => r.isFirst);
      return;
    }
    _visited.add(i);
    _index.value = i;
  }

  /// Onglet `i` dans sa propre pile de pages ; le retour système ne la dépile que si l'onglet est affiché.
  Widget _onglet(int i, int index) => NavigatorPopHandler(
    enabled: i == index,
    onPopWithResult: (_) => _navs[i].currentState?.maybePop(),
    child: Navigator(
      key: _navs[i],
      onGenerateRoute: (settings) =>
          MaterialPageRoute(settings: settings, builder: (_) => _page(i)),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= largeurDeuxColonnes;
    return ValueListenableBuilder(
      valueListenable: _index,
      builder: (context, index, _) {
        final stack = IndexedStack(
          key: _stackKey,
          index: index,
          children: [
            for (var i = 0; i < _destinations.length; i++)
              _visited.contains(i)
                  ? _onglet(i, index)
                  : const SizedBox.shrink(),
          ],
        );
        if (wide) {
          return Material(
            child: Row(
              children: [
                SafeArea(
                  right: false,
                  child: NavigationRail(
                    selectedIndex: index,
                    onDestinationSelected: _select,
                    labelType: NavigationRailLabelType.all,
                    destinations: [
                      for (final (icon, selected, label) in _destinations)
                        NavigationRailDestination(
                          icon: Icon(icon),
                          selectedIcon: Icon(selected),
                          label: Text(label),
                        ),
                    ],
                  ),
                ),
                const VerticalDivider(width: 1, thickness: 1),
                Expanded(child: stack),
              ],
            ),
          );
        }
        return Material(
          child: Column(
            children: [
              // La barre du bas porte la marge système : les pages au-dessus n'en ajoutent pas.
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeBottom: true,
                  child: stack,
                ),
              ),
              NavigationBar(
                selectedIndex: index,
                onDestinationSelected: _select,
                destinations: [
                  for (final (icon, selected, label) in _destinations)
                    NavigationDestination(
                      icon: Icon(icon),
                      selectedIcon: Icon(selected),
                      label: label,
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
