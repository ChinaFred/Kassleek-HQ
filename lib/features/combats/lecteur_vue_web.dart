import 'dart:async';
import 'dart:js_interop';

import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import 'lecteur_vue.dart';

/// Lecteur dans une iframe d'une autre origine que l'app : il ne voit ni la session ni les données de HQ.
/// N'accepte « prêt » que de cette iframe et de [lecteurOrigine] ; envoie le rapport à cette seule origine.
class VueLecteur extends StatefulWidget {
  const VueLecteur({
    super.key,
    required this.fight,
    required this.onPret,
    required this.onIndisponible,
  });

  /// Réponse brute de `fight/get`.
  final Map fight;
  final VoidCallback onPret;
  final VoidCallback onIndisponible;

  @override
  State<VueLecteur> createState() => _VueLecteurState();
}

class _VueLecteurState extends State<VueLecteur> {
  web.HTMLIFrameElement? _frame;
  Timer? _delai;
  bool _envoye = false;
  late final JSFunction _ecoute = _message.toJS;

  @override
  void initState() {
    super.initState();
    web.window.addEventListener('message', _ecoute);
    _delai = Timer(lecteurDelai, () {
      debugPrint(
        'Lecteur de combat : aucun « prêt » en ${lecteurDelai.inSeconds} s',
      );
      widget.onIndisponible();
    });
  }

  void _message(web.MessageEvent e) {
    final frame = _frame;
    if (_envoye || frame == null || e.origin != lecteurOrigine) return;
    if (!e.source.strictEquals(frame.contentWindow).toDart) return;
    final data = e.data.dartify();
    if (data is! Map || data['type'] != 'kassleek:ready') return;
    _envoye = true;
    _delai?.cancel();
    frame.contentWindow?.postMessage(
      {'type': 'kassleek:fight', 'fight': widget.fight}.jsify(),
      lecteurOrigine.toJS,
    );
    widget.onPret();
  }

  @override
  void dispose() {
    _delai?.cancel();
    web.window.removeEventListener('message', _ecoute);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView.fromTagName(
      tagName: 'iframe',
      onElementCreated: (Object element) {
        final frame = element as web.HTMLIFrameElement;
        // Attributs posés avant `src` : la page se charge déjà isolée.
        frame
          ..setAttribute('sandbox', 'allow-scripts allow-same-origin')
          ..allow = 'fullscreen; autoplay'
          ..style.border = '0'
          ..style.width = '100%'
          ..style.height = '100%'
          ..src = lecteurUrl(web.window.location.origin).toString();
        _frame = frame;
      },
    );
  }
}
