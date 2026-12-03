import 'package:material_ui/material_ui.dart';

import 'core/theme.dart';
import 'core/update/release.dart';
import 'features/combats/combats_page.dart';
import 'features/deploiement/deploiement_page.dart';
import 'features/equipe/comptes_page.dart';
import 'features/stats/stats_page.dart';

/// Coquille de l'app : quatre onglets, barre en bas sur téléphone, rail à gauche au-delà de 840 px.
/// Un onglet n'est construit qu'à sa première visite (pas d'appel serveur pour un onglet jamais ouvert),
/// puis garde son état.
class Accueil extends StatefulWidget {
  const Accueil({super.key, required this.isAdmin});
  final bool isAdmin;

  @override
  State<Accueil> createState() => _AccueilState();
}

class _AccueilState extends State<Accueil> {
  final _index = ValueNotifier<int>(0);
  final _visited = <int>{0};

  /// Garde l'état des onglets quand la disposition passe de la barre au rail.
  final _stackKey = GlobalKey();

  static const _destinations = [
    (Icons.groups_outlined, Icons.groups, 'Équipe'),
    (Icons.sports_kabaddi_outlined, Icons.sports_kabaddi, 'Combats'),
    (Icons.insights_outlined, Icons.insights, 'Stats'),
    (Icons.rocket_launch_outlined, Icons.rocket_launch, 'Déploiement'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) startUpdateChecks(context);
    });
  }

  @override
  void dispose() {
    _index.dispose();
    super.dispose();
  }

  Widget _page(int i) => switch (i) {
    0 => ComptesPage(isAdmin: widget.isAdmin),
    1 => const CombatsPage(),
    2 => const StatsPage(),
    _ => const DeploiementPage(),
  };

  void _select(int i) {
    _visited.add(i);
    _index.value = i;
  }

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
              _visited.contains(i) ? _page(i) : const SizedBox.shrink(),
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
