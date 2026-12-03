import 'package:material_ui/material_ui.dart';

import 'items.dart';

/// Apparence du poireau selon son niveau (`getLeekAppearance` du front Leek Wars).
int leekAppearance(int level) {
  if (level < 10) return 1;
  if (level < 20) return 2;
  if (level < 50) return 3;
  if (level < 80) return 4;
  if (level < 100) return 5;
  if (level < 150) return 6;
  if (level < 200) return 7;
  if (level < 250) return 8;
  if (level < 300) return 9;
  if (level < 301) return 10;
  return 11;
}

/// Nom de fichier de chaque skin qui existe en PNG sous `image/leek/` (`leek{N}_front_{nom}.png`).
/// Les autres skins du jeu n'existent qu'en SVG : l'avatar se replie sur une icône.
const leekSkinFiles = {
  1: 'green',
  2: 'blue',
  3: 'yellow',
  4: 'red',
  5: 'orange',
  6: 'magenta',
  7: 'cyan',
  8: 'purple',
  9: 'multi',
  10: 'rasta',
  11: 'white',
  12: 'black',
  13: 'alpha',
  14: 'apple',
  15: 'gold',
  16: 'pink',
  17: 'grey',
  18: 'turquoise',
  19: 'celestial_blue',
};

/// Avatar officiel d'un poireau (de face), selon son niveau et son skin. Repli sur une icône si le skin est
/// absent (document synchronisé avant l'ajout du champ), inconnu, ou si l'image ne se charge pas.
class LeekAvatar extends StatelessWidget {
  const LeekAvatar({
    super.key,
    required this.level,
    required this.skin,
    this.size = 40,
  });
  final int? level;
  final Object? skin;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fallback = Icon(
      Icons.eco,
      size: size * 0.7,
      color: Theme.of(context).colorScheme.primary,
    );
    final name = skin is int ? leekSkinFiles[skin] : null;
    if (name == null || level == null) {
      return SizedBox(
        width: size,
        height: size,
        child: Center(child: fallback),
      );
    }
    return LwImage(
      'leek/leek${leekAppearance(level!)}_front_$name',
      size: size,
      fallback: fallback,
    );
  }
}
