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

  /// Dossier affiché ('' : racine). Ouvert sur `Main` s'il existe.
  String _dossier = '';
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
        final main = _ias!
            .map((p) => p.split('/'))
            .where((s) => s.length > 1 && s.first.toLowerCase() == 'main')
            .map((s) => s.first)
            .firstOrNull;
        _dossier = main ?? '';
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

  /// Ligne d'une IA : `chemin` complet, `libelle` affiché (nom seul dans un dossier, chemin complet en recherche).
  Widget _ia(String chemin, String libelle) => ListTile(
    dense: true,
    leading: Icon(
      chemin == _actuelle
          ? Icons.radio_button_checked
          : Icons.radio_button_unchecked,
    ),
    title: Text(libelle),
    enabled: !_busy && chemin != _actuelle,
    onTap: () => _choisir(chemin),
  );

  /// Racine › Main › … : un appui remonte à ce niveau.
  Widget _filAriane() {
    final parts = _dossier.isEmpty ? <String>[] : _dossier.split('/');
    Widget niveau(String label, String chemin) => TextButton(
      onPressed: chemin == _dossier
          ? null
          : () => setState(() => _dossier = chemin),
      child: Text(label),
    );
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        niveau('Racine', ''),
        for (var i = 0; i < parts.length; i++) ...[
          const Icon(Icons.chevron_right, size: 18),
          niveau(parts[i], parts.sublist(0, i + 1).join('/')),
        ],
      ],
    );
  }

  /// Sous-dossiers puis IA du dossier affiché. L'IA actuelle hors de ce dossier : son dossier est marqué.
  Widget _contenu(List<String> ias) {
    if (ias.isEmpty) {
      return const EtatVide('Aucune IA sur ce compte : déploie d\'abord.');
    }
    final prefixe = _dossier.isEmpty ? '' : '$_dossier/';
    final dossiers = <String>{};
    final fichiers = <String>[];
    for (final p in ias) {
      if (!p.startsWith(prefixe)) continue;
      final reste = p.substring(prefixe.length);
      final i = reste.indexOf('/');
      if (i < 0) {
        fichiers.add(p);
      } else {
        dossiers.add(reste.substring(0, i));
      }
    }
    final tries = dossiers.toList()..sort();
    if (tries.isEmpty && fichiers.isEmpty) {
      return const EtatVide('Dossier vide.');
    }
    final actuelle = _actuelle;
    return ListView(
      children: [
        for (final d in tries)
          ListTile(
            dense: true,
            leading: const Icon(Icons.folder_outlined),
            title: Text(d),
            subtitle: actuelle != null && actuelle.startsWith('$prefixe$d/')
                ? const Text('Contient l\'IA actuelle')
                : null,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => setState(() => _dossier = '$prefixe$d'),
          ),
        for (final p in fichiers) _ia(p, p.substring(prefixe.length)),
      ],
    );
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
                hintText: 'Chercher une IA dans tous les dossiers',
              ),
              onChanged: (v) => setState(() => _filtre = v),
            ),
            if (_busy) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            if (f.isEmpty) _filAriane(),
            Expanded(
              child: f.isNotEmpty
                  ? (visibles!.isEmpty
                        ? const EtatVide('Aucune IA ne correspond.')
                        : ListView(
                            children: [for (final p in visibles) _ia(p, p)],
                          ))
                  : _contenu(ias),
            ),
          ],
        ],
      ),
    );
  }
}
