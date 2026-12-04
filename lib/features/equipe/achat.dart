import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/items.dart';
import '../../core/server.dart';

/// Bouton « Acheter » d'une arme ou d'une puce (J10), en habs, pour le compte `farmerId`. Prix et statut viennent du
/// catalogue (`price`, `buyable`, recopiés du marché par la synchro) ; les habs, du compte. Une confirmation annonce
/// le prix et les habs restants ; le serveur relit prix et habs avant d'acheter. Rien sans prix connu.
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
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final res = await callServer('buyItem', {
        'farmerId': widget.farmerId,
        'itemId': widget.itemId,
        'expectedPrice': price,
      });
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            (res as Map?)?['synced'] == false
                ? 'Acheté : $label. L\'inventaire se mettra à jour à la prochaine synchro.'
                : 'Acheté : $label. Il est dans l\'inventaire.',
          ),
        ),
      );
    } on ServerException catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Achat impossible : ${e.message}')),
      );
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
          final list = widget.kind == 'weapon' ? 'weapons' : 'chips';
          final owned = ((acc?['inventory']?[list] as List?) ?? const [])
              .where((x) => (x as Map)['template'] == widget.itemId)
              .fold<int>(
                0,
                (n, x) => n + ((x as Map)['quantity'] as int? ?? 1),
              );
          final short = habs != null && habs < price;
          return Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (owned > 0) Text('$owned dans l\'inventaire'),
              Tooltip(
                message: short
                    ? 'Le compte n\'a que $habs habs.'
                    : 'Acheter avec les habs du compte',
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
