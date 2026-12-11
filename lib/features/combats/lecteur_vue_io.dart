import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'lecteur_vue.dart';

/// Lecteur dans une WebView (Android), restreinte au site du lecteur. Le lecteur dit « prêt » par [canalLecteur] ;
/// le rapport lui est remis par `postMessage` sur sa propre origine (JSON encodé, jamais de texte concaténé).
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
  late final WebViewController _c;
  Timer? _delai;
  bool _fini = false;

  static final _hote = Uri.parse(lecteurOrigine).host;

  static bool _autorisee(String url) {
    final u = Uri.tryParse(url);
    return u != null && u.scheme == 'https' && u.host == _hote;
  }

  @override
  void initState() {
    super.initState();
    _c = WebViewController();
    // Android exige par défaut un geste de l'utilisateur dans la page avant tout son : le lecteur restait muet.
    final android = _c.platform;
    if (android is AndroidWebViewController) {
      android
          .setMediaPlaybackRequiresUserGesture(false)
          .catchError(
            (Object e) => debugPrint(
              'Lecteur de combat : son automatique non réglé : $e',
            ),
          );
    }
    _c
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(canalLecteur, onMessageReceived: _message)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (r) => _autorisee(r.url)
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
          onWebResourceError: (e) {
            if (e.isForMainFrame ?? false) {
              _indisponible('page du lecteur en échec : ${e.description}');
            }
          },
        ),
      )
      // Pas de page parente : le rapport vient de la page elle-même, d'où son origine en `?origin=`.
      ..loadRequest(lecteurUrl(lecteurOrigine));
    _delai = Timer(
      lecteurDelai,
      () => _indisponible('aucun « prêt » en ${lecteurDelai.inSeconds} s'),
    );
  }

  void _indisponible(String raison) {
    if (_fini) return;
    _fini = true;
    _delai?.cancel();
    debugPrint('Lecteur de combat indisponible : $raison');
    widget.onIndisponible();
  }

  Future<void> _message(JavaScriptMessage m) async {
    if (_fini || m.message != 'kassleek:ready') return;
    final url = await _c.currentUrl();
    if (_fini || url == null || !_autorisee(url)) return;
    _fini = true;
    _delai?.cancel();
    final message = jsonEncode({
      'type': 'kassleek:fight',
      'fight': widget.fight,
    });
    try {
      await _c.runJavaScript(
        'window.postMessage($message, ${jsonEncode(lecteurOrigine)});',
      );
    } catch (e) {
      _fini = false;
      _indisponible('rapport non remis : $e');
      return;
    }
    widget.onPret();
  }

  @override
  void dispose() {
    _delai?.cancel();
    _fini = true;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WebViewWidget(controller: _c);
}
