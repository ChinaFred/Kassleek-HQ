import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'release.dart';

const _channel = MethodChannel('kassleek/updates');
const _apkName = 'kassleek-hq-update.apk';
const _timeout = Duration(seconds: 8);
bool _checked = false;

const canOfferApkDownload = false;
void openApkDownload() {}

/// Android : lit `apk_release.json` une fois par lancement et propose la mise à jour si le
/// build en ligne dépasse celui de l'app. Sans réseau, rien ne s'affiche.
void startUpdateChecks(BuildContext context) {
  if (!Platform.isAndroid || _checked || appBuild == 0) return;
  _checked = true;
  _readRelease().then((r) {
    if (r != null && r.build > appBuild && context.mounted) {
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _UpdateDialog(r),
      );
    }
  });
}

class _Release {
  _Release(this.version, this.build, this.size, this.sha256, this.notes);
  final String version;
  final int build;
  final int size;
  final String sha256;
  final List<String> notes;
}

Future<_Release?> _readRelease() async {
  final client = HttpClient()..connectionTimeout = _timeout;
  try {
    final req = await client
        .getUrl(
          Uri.parse(
            '$hostingUrl/apk_release.json?t=${DateTime.now().millisecondsSinceEpoch}',
          ),
        )
        .timeout(_timeout);
    final res = await req.close().timeout(_timeout);
    if (res.statusCode != 200) {
      await res.drain<void>();
      return null;
    }
    final body = await res.transform(utf8.decoder).join().timeout(_timeout);
    final j = jsonDecode(body);
    if (j is! Map) throw const FormatException('pas un objet');
    final version = j['version'],
        build = j['build_number'],
        size = j['size_bytes'],
        sha = j['sha256'];
    if (version is! String ||
        !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version) ||
        build is! int ||
        build < 1 ||
        size is! int ||
        size < 1 ||
        size > 300000000 ||
        sha is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
      throw const FormatException('champ manquant ou mal formé');
    }
    final notes = [
      for (final n in (j['notes'] as List? ?? const []))
        if (n is String) n,
    ];
    return _Release(version, build, size, sha, notes);
  } on FormatException catch (e) {
    debugPrint('Manifeste de mise à jour illisible : ${e.message}');
    return null;
  } on IOException {
    // Pas de réseau : la vérification se refera au prochain lancement.
    return null;
  } on TimeoutException {
    return null;
  } finally {
    client.close(force: true);
  }
}

enum _Step { offer, permission, download, failure }

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog(this.release);
  final _Release release;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  _Step _step = _Step.offer;
  double _progress = 0;
  bool _cancel = false;
  String _error = '';

  String get _mb => (widget.release.size / 1e6).toStringAsFixed(0);

  Future<void> _start() async {
    final allowed =
        await _channel.invokeMethod<bool>('canRequestInstall') ?? false;
    if (!allowed) {
      setState(() => _step = _Step.permission);
      return;
    }
    await _download();
  }

  Future<void> _openSettings() async {
    try {
      await _channel.invokeMethod<bool>('openInstallSettings');
    } on PlatformException catch (e) {
      _fail('Réglage indisponible (${e.code}).');
    }
  }

  Future<void> _download() async {
    setState(() {
      _step = _Step.download;
      _progress = 0;
      _cancel = false;
    });
    final r = widget.release;
    final client = HttpClient()..connectionTimeout = _timeout;
    IOSink? sink;
    File? file;
    try {
      final dir = await _channel.invokeMethod<String>('updatesDir');
      file = File('$dir/$_apkName');
      final req = await client
          .getUrl(Uri.parse('$hostingUrl/app-release.apk'))
          .timeout(_timeout);
      final res = await req.close().timeout(_timeout);
      if (res.statusCode != 200) {
        await res.drain<void>();
        return _fail('Le serveur a répondu ${res.statusCode}.');
      }
      sink = file.openWrite();
      var received = 0;
      await for (final chunk in res.timeout(const Duration(seconds: 30))) {
        if (_cancel || !mounted) break;
        received += chunk.length;
        if (received > r.size) break;
        sink.add(chunk);
        setState(() => _progress = received / r.size);
      }
      await sink.close();
      sink = null;
      if (_cancel || !mounted) {
        await file.delete();
        if (mounted) setState(() => _step = _Step.offer);
        return;
      }
      if (received != r.size) {
        await file.delete();
        return _fail('Fichier reçu incomplet ou trop grand.');
      }
      await _channel.invokeMethod<bool>('installApk', {
        'expectedBuild': r.build,
        'expectedSha256': r.sha256,
      });
      if (mounted) Navigator.pop(context);
    } on PlatformException catch (e) {
      _fail(
        e.code == 'apk_invalid'
            ? 'Fichier refusé : empreinte ou version différente du manifeste.'
            : 'Installation impossible (${e.code}).',
      );
    } on IOException {
      _fail('Connexion perdue pendant le téléchargement.');
    } on TimeoutException {
      _fail('Le téléchargement ne répond plus.');
    } finally {
      await sink?.close();
      client.close(force: true);
    }
  }

  void _fail(String message) {
    if (mounted) {
      setState(() {
        _step = _Step.failure;
        _error = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.release;
    final later = TextButton(
      onPressed: () {
        _cancel = true;
        Navigator.pop(context);
      },
      child: const Text('Plus tard'),
    );
    return switch (_step) {
      _Step.offer => AlertDialog(
        title: const Text('Nouvelle version'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "Kass'leek HQ ${r.version} (build ${r.build}) est disponible. "
                'Tu as le build $appBuild. Téléchargement : $_mb Mo.',
              ),
              if (r.notes.isNotEmpty) ...[
                const SizedBox(height: 12),
                for (final n in r.notes) Text('• $n'),
              ],
            ],
          ),
        ),
        actions: [
          later,
          FilledButton(onPressed: _start, child: const Text('Mettre à jour')),
        ],
      ),
      _Step.permission => AlertDialog(
        title: const Text('Autorisation requise'),
        content: const Text(
          "Autorise Kass'leek HQ à installer des applications, puis reviens ici et touche « Continuer ».",
        ),
        actions: [
          later,
          TextButton(
            onPressed: _openSettings,
            child: const Text('Ouvrir les réglages'),
          ),
          FilledButton(onPressed: _start, child: const Text('Continuer')),
        ],
      ),
      _Step.download => AlertDialog(
        title: const Text('Téléchargement'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(value: _progress),
            const SizedBox(height: 8),
            Text('${(_progress * 100).toStringAsFixed(0)} % de $_mb Mo'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => _cancel = true,
            child: const Text('Annuler'),
          ),
        ],
      ),
      _Step.failure => AlertDialog(
        title: const Text('Mise à jour échouée'),
        content: Text(_error),
        actions: [
          later,
          FilledButton(onPressed: _download, child: const Text('Réessayer')),
        ],
      ),
    };
  }
}
