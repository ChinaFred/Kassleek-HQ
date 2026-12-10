import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/icones.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import 'fight_tile.dart';

/// Le combat se rejoue en défi : solo terminé entre deux poireaux (ni test, ni robot), avec sa graine. Un combat rangé avant
/// la graine (`seed` absent) la lit côté serveur dans son détail ; `seed: null` dit que Leek Wars ne l'a pas donnée. Le
/// serveur (`replayChallenge`) refait le contrôle.
bool peutRejouer(Map f) {
  final us = f['us'], them = f['them'], seed = f['seed'];
  return f['test'] != true &&
      f['status'] == 'done' &&
      f['type'] == 0 &&
      f['context'] != 0 &&
      us is List &&
      us.length == 1 &&
      them is List &&
      them.length == 1 &&
      ((them.first as Map?)?['id'] as num? ?? 0) > 0 &&
      (seed is num ? seed > 0 : !f.containsKey('seed'));
}

String _bilan(Map f) {
  final d = f['duration'];
  return '${resultLabel(f['result']).$2}${d is num ? ' en $d tours' : ''}';
}

/// Suites « rejeu » de la page d'analyse : sur un rejeu, le combat d'origine et les deux résultats côte à côte ; sur un
/// solo avec graine, le bouton « Rejouer en défi », puis le suivi du défi lancé jusqu'à son analyse dans HQ.
class RejeuEnDefi extends StatefulWidget {
  const RejeuEnDefi(this.f, {super.key});
  final Map f;

  @override
  State<RejeuEnDefi> createState() => _RejeuEnDefiState();
}

class _RejeuEnDefiState extends State<RejeuEnDefi> {
  bool _enCours = false;
  Object? _erreur;
  int? _lance;
  Timer? _timer;

  /// Relevés demandés après le lancement (toutes les 5 s, 2 min au plus) ; le serveur relève aussi toutes les 10 min.
  int _releves = 0;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _rejouer() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Rejouer en défi ?'),
        content: const Text(
          'Même carte et mêmes positions de départ ; l\'adversaire joue son IA d\'aujourd\'hui, pas celle du combat. '
          'Le résultat n\'est donc pas une preuve, c\'est un indice.\n\n'
          'Utilise un défi du compte sur Leek Wars.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Lancer le défi'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _enCours = true;
      _erreur = null;
    });
    try {
      final r = await callServer('replayChallenge', {
        'fightId': widget.f['id'],
      }) as Map;
      if (!mounted) return;
      setState(() => _lance = (r['fightId'] as num).toInt());
      _releves = 0;
      _timer = Timer(const Duration(seconds: 5), _relever);
    } catch (e) {
      // Journalisé par callServer (erreur de la fonction) ; affiché sous le bouton.
      debugPrint('Rejeu en défi du combat ${widget.f['id']} refusé : $e');
      if (mounted) setState(() => _erreur = e);
    } finally {
      if (mounted) setState(() => _enCours = false);
    }
  }

  /// Relève les combats en attente (`refreshFights`) tant que le défi n'est pas rangé.
  Future<void> _relever() async {
    final id = _lance;
    if (id == null || !mounted) return;
    try {
      final d = await FirebaseFirestore.instance.doc('fights/$id').get();
      if (d.data()?['status'] != 'pending') return;
      await callServer('refreshFights', {'fightId': id});
    } catch (e) {
      debugPrint('Relevé du défi $id : $e');
    }
    if (mounted && ++_releves < 24) {
      _timer = Timer(const Duration(seconds: 5), _relever);
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.f;
    final origine = f['replayOf'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (origine is num) _Origine(origine.toInt(), f),
        if (peutRejouer(f)) _suite(context),
      ],
    );
  }

  /// Page du poireau sur Leek Wars (ses derniers combats, défis compris), sinon le potager.
  Future<void> _voirSurLeekWars() async {
    final messenger = ScaffoldMessenger.of(context);
    final url = switch (widget.f['us']) {
      [{'id': final num leekId}, ...] =>
        'https://leekwars.com/leek/${leekId.toInt()}',
      _ => 'https://leekwars.com/garden',
    };
    final ok = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
    if (!ok) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Impossible d\'ouvrir Leek Wars.')),
      );
    }
  }

  Widget _suite(BuildContext context) {
    final theme = Theme.of(context);
    final id = _lance;
    if (id == null) {
      // Issue incertaine : le défi a peut-être été lancé ; pas de nouvel essai proposé avant une vérification sur Leek Wars.
      final incertain =
          _erreur is ServerException &&
          (_erreur as ServerException).reason == 'uncertain';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            icon: _enCours
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(HqIcons.rejouerEnDefi, size: 18),
            label: Text(_enCours ? 'Lancement du défi…' : 'Rejouer en défi'),
            onPressed: _enCours || incertain ? null : _rejouer,
          ),
          if (_erreur != null)
            Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 4),
              child: Text(
                switch (_erreur) {
                  final ServerException e => e.texte,
                  final e => '$e',
                },
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          if (incertain)
            TextButton.icon(
              icon: const Icon(HqIcons.voirSurLeekWars, size: 18),
              label: const Text('Voir sur Leek Wars'),
              onPressed: _voirSurLeekWars,
            ),
        ],
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Défi lancé (#$id)', style: theme.textTheme.titleMedium),
            TextButton.icon(
              icon: const Icon(HqIcons.voirSurLeekWars, size: 18),
              label: const Text('Voir sur Leek Wars'),
              onPressed: () => openFight(context, id),
            ),
            StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.doc('fights/$id').snapshots(),
              builder: (context, snap) {
                if (snap.hasError) {
                  debugPrint('Suivi du défi $id : ${snap.error}');
                  return Text('Suivi du défi illisible : ${snap.error}');
                }
                final d = snap.data?.data();
                if (d == null || d['status'] == 'pending') {
                  return Text(
                    'En attente du relevé par HQ…',
                    style: theme.textTheme.bodySmall,
                  );
                }
                if (d['status'] != 'done') {
                  return Text('${d['error'] ?? 'Défi non relevé.'}');
                }
                return TextButton.icon(
                  icon: const Icon(HqIcons.analyseCombat, size: 18),
                  label: Text('Analyse du rejeu · ${_bilan(d)}'),
                  onPressed: () => ouvrirAnalyseCombat(context, d),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// « Rejeu du combat #… » avec lien vers son analyse, et les deux résultats côte à côte si l'origine est rangée.
class _Origine extends StatefulWidget {
  const _Origine(this.id, this.f);
  final int id;
  final Map f;

  @override
  State<_Origine> createState() => _OrigineState();
}

class _OrigineState extends State<_Origine> {
  late final _lecture = FirebaseFirestore.instance
      .doc('fights/${widget.id}')
      .get();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final id = widget.id, f = widget.f;
    return FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      future: _lecture,
      builder: (context, snap) {
        if (snap.hasError) {
          debugPrint('Combat d\'origine $id illisible : ${snap.error}');
        }
        final o = snap.data?.data();
        final range = o != null && o['status'] == 'done';
        Widget ligne(String titre, Map c) => Row(
          children: [
            Icon(
              resultLabel(c['result']).$1,
              size: 18,
              color: lw.result(c['result']).text,
            ),
            const SizedBox(width: 6),
            Text('$titre : ${_bilan(c)}'),
          ],
        );
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextButton.icon(
                  icon: const Icon(HqIcons.analyseCombat, size: 18),
                  label: Text('Rejeu du combat #$id'),
                  onPressed: range
                      ? () => ouvrirAnalyseCombat(context, o)
                      : null,
                ),
                if (snap.hasError)
                  Text(
                    'Combat d\'origine illisible : ${snap.error}',
                    style: theme.textTheme.bodySmall,
                  ),
                if (range && f['status'] == 'done') ...[
                  ligne('Origine', o),
                  const SizedBox(height: 4),
                  ligne('Rejeu', f),
                ],
                const SizedBox(height: 4),
                Text(
                  'Même seed et même côté ; l\'adversaire jouait son IA du jour du rejeu : un indice, pas une preuve.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
