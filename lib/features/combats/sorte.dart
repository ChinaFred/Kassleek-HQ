import 'package:material_ui/material_ui.dart';

/// Sorte de combat, identique partout : type Leek Wars (0, 1, 2), clé `kind` du serveur (`fightSet.ts`) et libellé.
/// Null : toutes les sortes (« Tous », choix par défaut de l'éleveur).
enum Sorte {
  solo(0, 'solo', 'Solo'),
  fermier(1, 'farmer', 'Fermier'),
  equipe(2, 'team', 'Équipe');

  const Sorte(this.type, this.kind, this.libelle);
  final int type;
  final String kind;
  final String libelle;
}

/// Libellé d'un choix de sorte, « Tous » pour null.
String libelleSorte(Sorte? s) => s?.libelle ?? 'Tous';

/// Filtre « Tous / Solo / Fermier / Équipe ».
class FiltreSorte extends StatelessWidget {
  const FiltreSorte({super.key, required this.sorte, required this.onChanged});
  final Sorte? sorte;

  /// Null : filtre désactivé (calcul en cours).
  final ValueChanged<Sorte?>? onChanged;

  @override
  Widget build(BuildContext context) => SegmentedButton<Sorte?>(
    showSelectedIcon: false,
    segments: [
      for (final s in <Sorte?>[null, ...Sorte.values])
        ButtonSegment(value: s, label: Text(libelleSorte(s))),
    ],
    selected: {sorte},
    onSelectionChanged: onChanged == null ? null : (v) => onChanged!(v.first),
  );
}
