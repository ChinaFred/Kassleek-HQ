import 'package:material_ui/material_ui.dart';

import '../../core/etats.dart';
import '../../core/server.dart';

/// Ouvre le choix de l'IA jouée par un poireau (ADR-003, étape 4) : IA actuelle, IA du compte (recherche), confirmation,
/// puis `setLeekAi`. Indépendant du déploiement : déployer ne change aucune affectation.
Future<void> ouvrirIaJouee(BuildContext context, Map<String, dynamic> leek) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.85,
        child: _IaJouee(leekId: leek['id'] as int, nom: leek['name'] as String),
      ),
    );

class _IaJouee extends StatefulWidget {
  const _IaJouee({required this.leekId, required this.nom});
  final int leekId;
  final String nom;

  @override
  State<_IaJouee> createState() => _IaJoueeState();
}

class _IaJoueeState extends State<_IaJouee> {
  String? _actuelle;
  List<String>? _ias;
  Object? _erreur;
  String _filtre = '';
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _lire();
  }

  Future<void> _lire() async {
    setState(() {
      _erreur = null;
      _ias = null;
    });
    try {
      final r =
          await callServer('leekAiChoices', {'leekId': widget.leekId}) as Map;
      if (!mounted) return;
      setState(() {
        _actuelle = r['current'] as String?;
        _ias = ((r['ais'] as List?) ?? const []).cast<String>();
      });
    } catch (e) {
      debugPrint('IA du compte illisibles : $e');
      if (mounted) setState(() => _erreur = e);
    }
  }

  Future<void> _choisir(String ia) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Donner $ia à ${widget.nom} ?'),
        content: Text(
          'Actuelle : ${_actuelle ?? 'aucune'}.\n'
          'Le poireau jouera cette IA dès son prochain combat, classé ou de test.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Changer'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final r = await callServer('setLeekAi', {
        'leekId': widget.leekId,
        'aiPath': ia,
      }) as Map;
      if (!mounted) return;
      setState(() {
        _actuelle = r['current'] as String? ?? ia;
        _message = '${widget.nom} joue maintenant $_actuelle.';
      });
    } catch (e) {
      final texte = e is ServerException ? e.texte : '$e';
      debugPrint('Changement d\'IA refusé : $texte');
      if (mounted) setState(() => _message = 'Changement impossible : $texte');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ias = _ias;
    final f = _filtre.toLowerCase();
    final visibles = ias?.where((p) => p.toLowerCase().contains(f)).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('IA jouée · ${widget.nom}', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            'L\'IA que le poireau joue sur Leek Wars. Un déploiement ne la change pas.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          if (_erreur != null)
            EtatErreur(
              'Lecture des IA du compte impossible.',
              detail: _erreur,
              onRetry: _lire,
            )
          else if (ias == null)
            const EtatChargement()
          else ...[
            Text(
              'Actuelle : ${_actuelle ?? 'aucune IA'}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            if (_message != null) ...[
              const SizedBox(height: 6),
              Text(
                _message!,
                style: TextStyle(
                  color: _message!.startsWith('Changement impossible')
                      ? theme.colorScheme.error
                      : null,
                ),
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Chercher une IA',
              ),
              onChanged: (v) => setState(() => _filtre = v),
            ),
            if (_busy) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Expanded(
              child: visibles!.isEmpty
                  ? EtatVide(
                      ias.isEmpty
                          ? 'Aucune IA sur ce compte : déploie d\'abord.'
                          : 'Aucune IA ne correspond.',
                    )
                  : ListView(
                      children: [
                        for (final p in visibles)
                          ListTile(
                            dense: true,
                            leading: Icon(
                              p == _actuelle
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                            ),
                            title: Text(p),
                            enabled: !_busy && p != _actuelle,
                            onTap: () => _choisir(p),
                          ),
                      ],
                    ),
            ),
          ],
        ],
      ),
    );
  }
}
