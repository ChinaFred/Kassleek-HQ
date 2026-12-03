import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import 'release.dart';

Timer? _timer;
bool _shown = false;

/// Relit `release.json` au lancement puis toutes les 10 minutes ; un autre commit en ligne
/// affiche un bandeau « Recharger ». Une erreur réseau n'affiche rien et sera retentée.
void startUpdateChecks(BuildContext context) {
  if (_timer != null || appCommit.isEmpty) return;
  final messenger = ScaffoldMessenger.of(context);

  Future<void> check() async {
    if (_shown) return;
    try {
      final r = await web.window
          .fetch(
            '/release.json?t=${DateTime.now().millisecondsSinceEpoch}'.toJS,
          )
          .toDart;
      if (!r.ok) return;
      final j = jsonDecode((await r.text().toDart).toDart);
      final online = j is Map ? j['commit'] : null;
      if (online is! String || online == appCommit) return;
      _shown = true;
      _timer?.cancel();
      messenger.showMaterialBanner(
        MaterialBanner(
          leading: const Icon(Icons.system_update),
          content: const Text(
            "Une nouvelle version de Kass'leek HQ est en ligne.",
          ),
          actions: [
            TextButton(
              onPressed: () => web.window.location.reload(),
              child: const Text('Recharger'),
            ),
          ],
        ),
      );
    } catch (e) {
      debugPrint('Vérification de version impossible : $e');
    }
  }

  check();
  _timer = Timer.periodic(const Duration(minutes: 10), (_) => check());
}

const canOfferApkDownload = true;

void openApkDownload() =>
    web.window.open('$hostingUrl/app-release.apk', '_blank');
