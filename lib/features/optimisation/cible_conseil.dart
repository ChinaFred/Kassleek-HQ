import 'package:material_ui/material_ui.dart';

import '../../core/icones.dart';
import '../../core/items.dart';
import '../../core/theme.dart';
import '../equipe/achat.dart';
import '../equipe/equiper.dart';
import '../equipe/poireau_page.dart';

/// Cible vérifiée par le serveur : gains de capital et coût, ou objet avec son état en direct (porté, dans
/// l'inventaire, à acheter) et l'objet remplacé. Fil actif (`farmerId` connu) : actions « Préparer cette
/// répartition », « Acheter », « Équiper ».
class CibleConseil extends StatelessWidget {
  const CibleConseil(this.t, {super.key, this.leekId, this.farmerId});
  final Map<String, dynamic> t;
  final int? leekId;
  final int? farmerId;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lw = LwColors.of(context);
    final actif = farmerId != null && leekId != null;
    final Widget body;
    if (t['type'] == 'capital') {
      final gains = Map<String, dynamic>.from(t['gains'] as Map);
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final e in gains.entries)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StatIcon(e.key, size: 18),
                    const SizedBox(width: 4),
                    Text(
                      '+${e.value} ${statLabels[e.key] ?? e.key}',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: lw.stat(e.key, scheme),
                      ),
                    ),
                  ],
                ),
              Text(
                'coût ${t['cost']} / ${t['capital']} capital',
                style: TextStyle(color: lw.gold, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          if (actif)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: OutlinedButton.icon(
                icon: const Icon(HqIcons.preparerCapital),
                label: const Text('Préparer cette répartition'),
                // Rien n'est dépensé ici : la fiche s'ouvre avec les points en attente, à valider là-bas.
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => PoireauPage(
                      leekId: leekId!,
                      capitalPrepare: {
                        for (final e in gains.entries)
                          if (e.value is num) e.key: (e.value as num).toInt(),
                      },
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    } else {
      final kind = t['kind'] as String;
      final item = t['item'] as int;
      body = ValueListenableBuilder(
        valueListenable: catalog,
        builder: (context, cat, _) {
          final info = cat['${kind}_$item'] as Map?;
          Widget ligne(String? etat) => Row(
            children: [
              ItemImage(
                kind: kind,
                name: info?['name'] as String? ?? '${t['name']}',
                size: 32,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${t['name']} (niv. ${t['level']})'
                  '${etat == null ? '' : ' · $etat'}'
                  '${t['replacesName'] == null || etat == 'équipé' ? '' : ' · remplace ${t['replacesName']}'}',
                ),
              ),
            ],
          );
          if (leekId == null) return ligne(null);
          // État lu en direct (et non le statut figé à la vérification) ; actions sous la ligne : dans une Row,
          // le message de résultat (pleine largeur) écrasait le texte.
          return PoireauEtCompte(
            leekId: leekId!,
            builder: (context, leek, account) {
              final etat = leek == null || account == null
                  ? null
                  : etatObjet(
                      kind: kind,
                      item: item,
                      leek: leek,
                      account: account,
                    );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ligne(switch (etat) {
                    EtatObjet.porte => 'équipé',
                    EtatObjet.inventaire => 'dans l\'inventaire',
                    EtatObjet.absent => 'à acheter',
                    null => null,
                  }),
                  if (actif && etat != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, left: 40),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          EquiperBouton(
                            leekId: leekId!,
                            kind: kind,
                            itemId: item,
                            replaces: (t['replaces'] as num?)?.toInt(),
                          ),
                          if (etat != EtatObjet.porte)
                            AcheterBouton(
                              farmerId: farmerId!,
                              kind: kind,
                              itemId: item,
                            ),
                        ],
                      ),
                    ),
                ],
              );
            },
          );
        },
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Cible vérifiée par le serveur',
            style: TextStyle(color: lw.greenText, fontSize: 12),
          ),
          const SizedBox(height: 2),
          body,
        ],
      ),
    );
  }
}
