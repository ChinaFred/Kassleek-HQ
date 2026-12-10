import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/icones.dart';
import '../../core/items.dart';
import '../../core/theme.dart';
import '../../core/server.dart';
import 'equiper.dart';

/// Bouton « Acheter » d'une arme ou d'une puce (J10), en habs, pour le compte `farmerId`. Prix et statut viennent du
/// catalogue (`price`, `buyable`, recopiés du marché par la synchro) ; les habs, du compte. Une confirmation annonce
/// le prix et les habs restants ; le serveur relit prix et habs avant d'acheter. Rien sans prix connu. Objet déjà
/// dans l'inventaire : état « Dans l'inventaire » et « Racheter » discret.
class AcheterBouton extends StatefulWidget {
  const AcheterBouton({
    super.key,
    required this.farmerId,
    required this.kind,
    required this.itemId,
  });
  final int farmerId;
  final String kind;
  final int itemId;

  @override
  State<AcheterBouton> createState() => _AcheterBoutonState();
}

class _AcheterBoutonState extends State<AcheterBouton> {
  bool _busy = false;

  /// Résultat du dernier achat, affiché sous le bouton : visible même quand le bouton est dans une fenêtre, qui
  /// cache les messages du bas de l'écran. `(texte, erreur ?)`.
  (String, bool)? _resultat;
  late final _account = FirebaseFirestore.instance
      .doc('accounts/${widget.farmerId}')
      .snapshots();

  Future<void> _buy(String label, int price, int? habs) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Acheter $label ?'),
        content: Text(
          [
            'Prix : $price habs, payés par le compte.',
            if (habs != null) 'Habs du compte : $habs → ${habs - price}.',
            'L\'objet arrive dans l\'inventaire du compte. Il se revend 80 % de son prix sur le marché de Leek Wars.',
          ].join('\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Acheter ($price habs)'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _resultat = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    try {
      final res = await callServer('buyItem', {
        'farmerId': widget.farmerId,
        'itemId': widget.itemId,
        'expectedPrice': price,
      });
      final texte = (res as Map?)?['synced'] == false
          ? 'Acheté : $label. L\'inventaire se mettra à jour à la prochaine synchro.'
          : 'Acheté : $label.';
      if (mounted) setState(() => _resultat = (texte, false));
      messenger.showSnackBar(SnackBar(content: Text(texte)));
    } catch (e) {
      // Toute erreur, même inattendue (réseau, délai), est affichée : jamais d'achat muet.
      // Réseau, délai ou erreur interne : l'achat a pu passer, on ne dit pas « impossible » (risque de double achat).
      final incertain =
          e is! ServerException ||
          RegExp(r'\[(unavailable|deadline-exceeded|internal)\]$')
              .hasMatch(e.message);
      final texte = incertain
          ? 'Résultat incertain : lance une synchro (⟳) et vérifie l\'inventaire avant de racheter.'
          : 'Achat impossible : ${e.message}';
      debugPrint(texte);
      if (mounted) setState(() => _resultat = (texte, true));
      messenger.showSnackBar(SnackBar(content: Text(texte)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: catalog,
    builder: (context, cat, _) {
      final info = cat['${widget.kind}_${widget.itemId}'] as Map?;
      final price = info?['price'];
      if (info == null || info['buyable'] != true || price is! num) {
        return const SizedBox.shrink();
      }
      final label = itemLabel(info, widget.itemId);
      return StreamBuilder(
        stream: _account,
        builder: (context, snap) {
          final acc = snap.data?.data();
          final habs = (acc?['habs'] as num?)?.toInt();
          final owned = quantiteEnInventaire(acc, widget.kind, widget.itemId);
          final short = habs != null && habs < price;
          final r = _resultat;
          final tip = short
              ? 'Le compte n\'a que $habs habs.'
              : 'Acheter avec les habs du compte';
          return Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (r != null)
                SizedBox(
                  width: double.infinity,
                  child: Text(
                    r.$1,
                    style: TextStyle(
                      color: r.$2
                          ? Theme.of(context).colorScheme.error
                          : LwColors.of(context).winText,
                    ),
                  ),
                ),
              // Déjà en inventaire : l'état d'abord, racheter reste possible mais discret (même confirmation).
              if (owned > 0) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(HqIcons.inventaire, size: 18),
                    const SizedBox(width: 6),
                    Text('Dans l\'inventaire${owned > 1 ? ' (×$owned)' : ''}'),
                  ],
                ),
                Tooltip(
                  message: '$tip · ${price.toInt()} habs',
                  child: TextButton(
                    onPressed: _busy || short
                        ? null
                        : () => _buy(label, price.toInt(), habs),
                    child: Text(_busy ? 'Achat…' : 'Racheter'),
                  ),
                ),
              ] else
                Tooltip(
                  message: tip,
                  child: FilledButton.tonalIcon(
                    icon: const Icon(Icons.shopping_cart_outlined),
                    label: Text(
                      _busy ? 'Achat…' : 'Acheter · ${price.toInt()} habs',
                    ),
                    onPressed: _busy || short
                        ? null
                        : () => _buy(label, price.toInt(), habs),
                  ),
                ),
            ],
          );
        },
      );
    },
  );
}
