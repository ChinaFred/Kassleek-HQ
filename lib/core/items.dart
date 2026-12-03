import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

/// Catalogue des items (template -> nom, niveau), écrit par la synchro.
final Stream<Map<String, dynamic>> catalogStream = FirebaseFirestore.instance
    .doc('meta/catalog')
    .snapshots()
    .map((s) => (s.data()?['items'] as Map<String, dynamic>?) ?? {});

/// Image officielle d'un item, chargée depuis leekwars.com (pas de copie des assets).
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
  Widget build(BuildContext context) {
    return Tooltip(
      message: name,
      child: Image.network(
        'https://leekwars.com/image/$kind/$name.png',
        width: size,
        height: size,
        webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
        errorBuilder: (_, _, _) => SizedBox(
          width: size,
          height: size,
          child: Center(
            child: Text(
              name,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 10),
            ),
          ),
        ),
      ),
    );
  }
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
