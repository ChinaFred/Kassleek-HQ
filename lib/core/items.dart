import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

/// Catalogue des items (template -> nom, niveau), écrit par la synchro.
final Stream<Map<String, dynamic>> catalogStream = FirebaseFirestore.instance
    .doc('meta/catalog')
    .snapshots()
    .map((s) => (s.data()?['items'] as Map<String, dynamic>?) ?? {});

/// Image officielle de Leek Wars, chargée depuis leekwars.com (pas de copie des assets).
/// `path` : chemin sous `/image/`, sans extension (ex. `charac/life`, `weapon/pistol`).
/// En cas d'échec de chargement, affiche `fallback` (par défaut une icône).
class LwImage extends StatelessWidget {
  const LwImage(
    this.path, {
    super.key,
    this.size = 48,
    this.fallback,
    this.tooltip,
  });
  final String path;
  final double size;
  final Widget? fallback;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final image = Image.network(
      'https://leekwars.com/image/$path.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
      errorBuilder: (_, _, _) => SizedBox(
        width: size,
        height: size,
        child: Center(
          child:
              fallback ??
              Icon(
                Icons.image_not_supported_outlined,
                size: size * 0.6,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
      ),
    );
    return tooltip == null ? image : Tooltip(message: tooltip, child: image);
  }
}

/// Image d'une arme ou d'une puce ; repli sur son nom.
class ItemImage extends StatelessWidget {
  const ItemImage({
    super.key,
    required this.kind,
    required this.name,
    this.size = 48,
  });
  final String kind; // 'weapon' ou 'chip'
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) => LwImage(
    '$kind/$name',
    size: size,
    tooltip: name,
    fallback: Text(
      name,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 10),
    ),
  );
}

/// Icône officielle d'une caractéristique (clé de [statLabels]).
class StatIcon extends StatelessWidget {
  const StatIcon(this.stat, {super.key, this.size = 22});
  final String stat;
  final double size;

  @override
  Widget build(BuildContext context) => LwImage(
    'charac/$stat',
    size: size,
    tooltip: statLabels[stat],
    fallback: Icon(Icons.circle, size: size * 0.5),
  );
}

/// Icône du talent.
class TalentIcon extends StatelessWidget {
  const TalentIcon({super.key, this.size = 18});
  final double size;

  @override
  Widget build(BuildContext context) => LwImage(
    'talent',
    size: size,
    fallback: Icon(Icons.emoji_events_outlined, size: size),
  );
}

/// Libellés des caractéristiques d'un poireau (clés de `leeks.stats` et des résumés de combat).
const statLabels = {
  'life': 'Vie',
  'strength': 'Force',
  'wisdom': 'Sagesse',
  'agility': 'Agilité',
  'resistance': 'Résistance',
  'science': 'Science',
  'magic': 'Magie',
  'frequency': 'Fréquence',
  'tp': 'PT',
  'mp': 'PM',
  'cores': 'Cœurs',
  'ram': 'RAM',
};
