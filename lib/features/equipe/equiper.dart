import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/icones.dart';
import '../../core/items.dart';
import '../../core/server.dart';
import '../../core/theme.dart';

/// Où en est un objet pour un poireau : porté par lui, rangé dans l'inventaire du compte, ou ni l'un ni l'autre.
enum EtatObjet { porte, inventaire, absent }

List<Map> _liste(Map? doc, String champ) =>
    ((doc?[champ] as List?) ?? const []).whereType<Map>().toList();

String _champ(String kind) => kind == 'weapon' ? 'weapons' : 'chips';

/// Exemplaires du modèle `item` dans l'inventaire du compte (objets libres, hors objets portés).
int quantiteEnInventaire(Map? account, String kind, int item) =>
    _liste(account?['inventory'] as Map?, _champ(kind))
        .where((x) => x['template'] == item)
        .fold(0, (n, x) => n + ((x['quantity'] as num?)?.toInt() ?? 1));

/// État de l'objet `item` (id de modèle) pour le poireau `leek`, d'après le compte `account`, lus en direct.
EtatObjet etatObjet({
  required String kind,
  required int item,
  required Map? leek,
  required Map? account,
}) {
  if (_liste(leek, _champ(kind)).any((x) => x['template'] == item)) {
    return EtatObjet.porte;
  }
  return quantiteEnInventaire(account, kind, item) > 0
      ? EtatObjet.inventaire
      : EtatObjet.absent;
}

/// Modèle que le serveur retirera vraiment en équipant : `replaces` s'il est encore porté et que les emplacements
/// sont pleins (maximum connu), sinon null (place libre, ou objet à retirer qui n'est plus porté).
int? retraitAnnonce({
  required String kind,
  required int? replaces,
  required Map? leek,
}) {
  if (replaces == null) return null;
  final porte = _liste(leek, _champ(kind));
  final max = leek?[kind == 'weapon' ? 'maxWeapons' : 'maxChips'];
  if (max is! num || porte.length < max) return null;
  return porte.any((x) => x['template'] == replaces) ? replaces : null;
}

/// Lit en direct le poireau `leekId` puis le compte qui le possède, et les passe à `builder` (null tant qu'ils
/// arrivent). Une lecture en échec s'affiche à la place.
class PoireauEtCompte extends StatefulWidget {
  const PoireauEtCompte({
    super.key,
    required this.leekId,
    required this.builder,
  });
  final int leekId;
  final Widget Function(
    BuildContext context,
    Map<String, dynamic>? leek,
    Map<String, dynamic>? account,
  )
  builder;

  @override
  State<PoireauEtCompte> createState() => _PoireauEtCompteState();
}

class _PoireauEtCompteState extends State<PoireauEtCompte> {
  late final _leek = FirebaseFirestore.instance
      .doc('leeks/${widget.leekId}')
      .snapshots();
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _account;
  int? _farmerId;

  Widget _erreur(BuildContext context, String quoi, Object? e) {
    debugPrint('$quoi illisible : $e');
    return Text(
      '$quoi illisible : état de l\'objet inconnu.',
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    );
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: _leek,
    builder: (context, lSnap) {
      if (lSnap.hasError) return _erreur(context, 'Poireau', lSnap.error);
      final leek = lSnap.data?.data();
      final farmerId = (leek?['farmerId'] as num?)?.toInt();
      if (farmerId == null) return widget.builder(context, leek, null);
      if (farmerId != _farmerId) {
        _farmerId = farmerId;
        _account = FirebaseFirestore.instance
            .doc('accounts/$farmerId')
            .snapshots();
      }
      return StreamBuilder(
        stream: _account,
        builder: (context, aSnap) {
          if (aSnap.hasError) return _erreur(context, 'Compte', aSnap.error);
          return widget.builder(context, leek, aSnap.data?.data());
        },
      );
    },
  );
}

/// Bouton « Équiper » d'une arme ou d'une puce (id de modèle `itemId`) sur le poireau `leekId`, par `equipTarget`.
/// Selon les données en direct : porté → « Équipé sur … » (état) ; en inventaire → bouton, « à la place de X » si
/// `replaces` est porté et les emplacements pleins ; absent → rien. Une confirmation annonce l'action ; si les
/// emplacements sont pleins sans objet à retirer connu, l'éleveur choisit l'objet à retirer.
class EquiperBouton extends StatefulWidget {
  const EquiperBouton({
    super.key,
    required this.leekId,
    required this.kind,
    required this.itemId,
    this.replaces,
  });
  final int leekId;
  final String kind;
  final int itemId;

  /// Modèle de l'objet porté que la recommandation remplace ; null : aucun.
  final int? replaces;

  @override
  State<EquiperBouton> createState() => _EquiperBoutonState();
}

class _EquiperBoutonState extends State<EquiperBouton> {
  bool _busy = false;

  /// Dernier résultat, affiché sous le bouton (visible dans une fenêtre) : texte, erreur ?, remplacement à
  /// réessayer (null : pas de « Réessayer »).
  (String, bool, int?)? _resultat;
  bool _reessayable = false;

  String _nom(Map cat, int template) =>
      itemLabel(cat['${widget.kind}_$template'] as Map?, template);

  Future<void> _confirmer(Map leek, Map cat, int? retrait) async {
    final y = _nom(cat, widget.itemId);
    final p = '${leek['name']}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Équiper sur $p ?'),
        content: Text(
          retrait == null
              ? 'Équipe $y.'
              : 'Retire ${_nom(cat, retrait)}, équipe $y.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Équiper'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) await _equiper(leek, cat, retrait);
  }

  /// Choix de l'objet à retirer parmi ceux du même genre portés par le poireau ; null : annulé.
  Future<int?> _choisirRetrait(Map leek, Map cat, String pourquoi) {
    final portes = _liste(leek, _champ(widget.kind));
    return showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(
          'Retirer quel objet pour équiper ${_nom(cat, widget.itemId)} ?',
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(pourquoi),
          ),
          for (final it in portes)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, it['template'] as int),
              child: Row(
                children: [
                  ItemImage(
                    kind: widget.kind,
                    name:
                        (cat['${widget.kind}_${it['template']}']
                                as Map?)?['name']
                            as String? ??
                        '#${it['template']}',
                    size: 32,
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(_nom(cat, it['template'] as int))),
                ],
              ),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
        ],
      ),
    );
  }

  Future<void> _equiper(Map leek, Map cat, int? retrait) async {
    setState(() {
      _busy = true;
      _resultat = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    final p = '${leek['name']}';
    try {
      final res = await callServer('equipTarget', {
        'leekId': widget.leekId,
        'kind': widget.kind,
        'item': widget.itemId,
        'replaces': ?retrait,
      });
      final r = (res as Map?) ?? const {};
      final y = r['equipped'] as String? ?? _nom(cat, widget.itemId);
      final x = r['removed'] as String?;
      final texte = r['alreadyEquipped'] == true
          ? '$y était déjà équipé sur $p.'
          : '$y équipé sur $p${x == null ? '' : ' à la place de $x'}.';
      if (mounted) setState(() => _resultat = (texte, false, null));
      messenger.showSnackBar(SnackBar(content: Text(texte)));
    } on ServerException catch (e) {
      if (!mounted) return;
      if (e.reason == 'choose-replacement') {
        setState(() => _busy = false);
        final choix = await _choisirRetrait(leek, cat, e.texte);
        if (choix != null && mounted) await _equiper(leek, cat, choix);
        return;
      }
      // `add-failed` : le message dit si l'objet retiré a été remis ; on ne relance pas un échange à moitié fait.
      final reessayer = e.reason != 'add-failed';
      setState(() {
        _resultat = (e.texte, true, retrait);
        _reessayable = reessayer;
      });
      messenger.showSnackBar(SnackBar(content: Text(e.texte)));
    } catch (e) {
      debugPrint('Équipement impossible : $e');
      final texte = 'Équipement impossible : $e';
      if (mounted) {
        setState(() {
          _resultat = (texte, true, retrait);
          _reessayable = true;
        });
      }
      messenger.showSnackBar(SnackBar(content: Text(texte)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: catalog,
    builder: (context, cat, _) => PoireauEtCompte(
      leekId: widget.leekId,
      builder: (context, leek, account) {
        if (leek == null || account == null) return const SizedBox.shrink();
        final etat = etatObjet(
          kind: widget.kind,
          item: widget.itemId,
          leek: leek,
          account: account,
        );
        final r = _resultat;
        final p = '${leek['name']}';
        final lw = LwColors.of(context);
        final retrait = retraitAnnonce(
          kind: widget.kind,
          replaces: widget.replaces,
          leek: leek,
        );
        final Widget? action = switch (etat) {
          EtatObjet.porte => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(HqIcons.equipe, size: 18, color: lw.greenText),
              const SizedBox(width: 6),
              Text(
                'Équipé sur $p',
                style: TextStyle(
                  color: lw.greenText,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          EtatObjet.inventaire => FilledButton.icon(
            icon: const Icon(HqIcons.equiper),
            label: Text(
              _busy
                  ? 'Équipement…'
                  : 'Équiper sur $p'
                        '${retrait == null ? '' : ' à la place de ${_nom(cat, retrait)}'}',
            ),
            onPressed: _busy ? null : () => _confirmer(leek, cat, retrait),
          ),
          EtatObjet.absent => null,
        };
        if (action == null && r == null) return const SizedBox.shrink();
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
                        : lw.winText,
                  ),
                ),
              ),
            ?action,
            if (r != null && r.$2 && _reessayable && etat != EtatObjet.porte)
              OutlinedButton.icon(
                icon: const Icon(HqIcons.reessayer),
                label: const Text('Réessayer'),
                onPressed: _busy ? null : () => _equiper(leek, cat, r.$3),
              ),
          ],
        );
      },
    ),
  );
}
