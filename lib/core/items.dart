import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

final _catalog = ValueNotifier<Map<String, dynamic>>({});
StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _catalogSub;

/// Catalogue des items (`weapon_<id>` / `chip_<id>` -> nom, niveau), écrit par la synchro.
/// Une seule écoute Firestore, démarrée au premier usage et partagée par tous les écrans : chaque
/// `ValueListenableBuilder` reçoit la dernière valeur connue. Un flux Firestore ne sert qu'un abonné ;
/// partagé entre plusieurs `StreamBuilder`, il laissait les suivants sans données (« #37 » au lieu de « pistol »).
/// Après une erreur, l'écoute repart au prochain usage.
ValueListenable<Map<String, dynamic>> get catalog {
  _catalogSub ??= FirebaseFirestore.instance
      .doc('meta/catalog')
      .snapshots()
      .listen(
        (s) => _catalog.value =
            (s.data()?['items'] as Map<String, dynamic>?) ?? {},
        onError: (Object e) {
          debugPrint('Catalogue des items illisible : $e');
          _catalogSub = null;
        },
      );
  return _catalog;
}

/// Nom affiché d'un objet du catalogue : nom français du jeu, sinon nom anglais, sinon `#id`.
String itemLabel(Map? info, Object id) =>
    (info?['fr'] as String?) ?? (info?['name'] as String?) ?? '#$id';

/// Constante LeekScript d'un objet (`WEAPON_DOUBLE_GUN`, `CHIP_SPARK`), formée comme dans la documentation du jeu.
String itemConstant(String kind, String name) =>
    '${kind == 'weapon' ? 'WEAPON' : 'CHIP'}_${name.toUpperCase()}';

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
    // Sur le web, relais de même origine (`/lwimg`, fonction lwImage) : Leek Wars n'envoie pas d'en-tête CORS,
    // et une image sans CORS devient un élément HTML qui passe devant les fenêtres.
    final image = Image.network(
      kIsWeb ? '/lwimg/$path.png' : 'https://leekwars.com/image/$path.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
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

/// Image d'une arme ou d'une puce ; repli sur son nom (ou une icône dans une petite case).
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
    // Repli sur une ligne : icône seule sous 32 px, nom tronqué au-delà (jamais coupé en deux lignes).
    fallback: size < 32
        ? Icon(
            kind == 'weapon' ? Icons.gps_fixed : Icons.memory,
            size: size * 0.7,
          )
        : Text(
            name,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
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

/// Effet de chaque caractéristique en combat (aide des infobulles).
const statHelp = {
  'life': 'Dégâts que le poireau encaisse avant de mourir.',
  'strength': 'Augmente les dégâts des armes et des puces.',
  'wisdom': 'Augmente les soins et le vol de vie.',
  'agility': 'Augmente les chances de coup critique et le renvoi de dégâts.',
  'resistance': 'Augmente les boucliers.',
  'science': 'Augmente les boosts et les dégâts nova.',
  'magic': 'Augmente les entraves et les dégâts de poison.',
  'frequency':
      'Plus elle est haute, plus le poireau a de chances de jouer en premier.',
  'tp': 'Points de tour : actions possibles par tour (armes, puces).',
  'mp': 'Points de mouvement : cases parcourues par tour.',
  'cores': 'Chaque cœur ajoute 1 million d\'opérations à l\'IA par tour.',
  'ram':
      'Chaque unité ajoute 1 emplacement de puce et de la mémoire pour l\'IA.',
};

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
