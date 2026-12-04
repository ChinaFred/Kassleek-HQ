import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/etats.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../reglages/cle_claude_dialog.dart';
import '../reglages/menu_compte.dart';

/// Profil (poids du livre) et répliques de l'IA d'un poireau (J11), lus dans le dépôt d'IA de l'éleveur
/// (`leekAiSettings`). L'éleveur modifie dans l'app ; « Demander ce changement » ouvre une issue dans le dépôt
/// (`requestAiChange`) : rien n'est écrit dans le code. Lecture à l'affichage.
class ReglagesIa extends StatefulWidget {
  const ReglagesIa({super.key, required this.leek});
  final Map<String, dynamic> leek;

  @override
  State<ReglagesIa> createState() => _ReglagesIaState();
}

class _ReglagesIaState extends State<ReglagesIa> {
  Map<String, dynamic>? _data;
  Object? _error;
  bool _loading = true;

  int get _leekId => widget.leek['id'] as int;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    await _fetch();
  }

  Future<void> _fetch() async {
    try {
      final r = await callServer('leekAiSettings', {'leekId': _leekId});
      if (!mounted) return;
      setState(() {
        _data = Map<String, dynamic>.from(r as Map);
        _loading = false;
      });
    } catch (e) {
      // Journalisé par EtatErreur à l'affichage (et par callServer pour une erreur de la fonction).
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading) {
      return const EtatChargement(message: 'Lecture du dépôt d\'IA…');
    }
    if (_error != null) {
      return EtatErreur(
        'Dépôt d\'IA illisible.',
        detail: _error,
        onRetry: _load,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Lus dans ton dépôt d\'IA ; un changement devient une issue.',
          style: theme.textTheme.bodyMedium,
        ),
        Text(
          '${_data!['repo']} · ${_data!['bookPath'] ?? 'aucun livre pour ce poireau'}',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        if (_data!['bookPath'] != null)
          _Profil(leekId: _leekId, data: _data!, onSent: _load),
        const SizedBox(height: 12),
        _Repliques(
          leekId: _leekId,
          leekName: '${widget.leek['name']}',
          data: _data!,
          onSent: _load,
        ),
        const SizedBox(height: 12),
        _Demandes(leekId: _leekId),
      ],
    );
  }
}

/// Page « IA de `nom` » ouverte depuis la fiche du poireau : profil et répliques, lus à l'ouverture.
class IaPoireauPage extends StatelessWidget {
  const IaPoireauPage({super.key, required this.leek});
  final Map<String, dynamic> leek;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('IA de ${leek['name']}'),
          Text(
            '${leek['farmerName']}${leek['teamName'] == null ? '' : ' · équipe ${leek['teamName']}'}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: const [MenuCompte()],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: largeurLectureMax),
            child: ReglagesIa(leek: leek),
          ),
        ),
      ],
    ),
  );
}

/// Envoie une demande de changement (issue) après confirmation ; rend vrai si l'issue est ouverte.
Future<bool> _demander(
  BuildContext context,
  Map<String, dynamic> payload,
  String resume,
) async {
  final note = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Ouvrir une issue ?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$resume\n\nL\'issue est ouverte dans ton dépôt d\'IA. Le code ne change qu\'une fois l\'issue traitée et '
            'la version déployée.',
          ),
          const SizedBox(height: 8),
          TextField(
            controller: note,
            maxLength: 1000,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Note (facultatif)',
              hintText: 'Pourquoi ce changement',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Ouvrir l\'issue'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final r = await callServer('requestAiChange', {
      ...payload,
      'note': note.text,
    });
    messenger.showSnackBar(
      SnackBar(
        content: Text('Issue n° ${(r as Map)['number']} ouverte.'),
        duration: const Duration(seconds: 6),
      ),
    );
    return true;
  } on ServerException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
    return false;
  }
}

/// Poids du profil, chacun avec ses niveaux nommés (`WeightLevels.ts`) ; les poids changés sont marqués.
class _Profil extends StatefulWidget {
  const _Profil({
    required this.leekId,
    required this.data,
    required this.onSent,
  });
  final int leekId;
  final Map<String, dynamic> data;
  final VoidCallback onSent;

  @override
  State<_Profil> createState() => _ProfilState();
}

class _ProfilState extends State<_Profil> {
  final _wanted = <String, String>{};
  bool _busy = false;

  List<Map> get _weights => ((widget.data['weights'] as List?) ?? []).cast();
  Map<String, Map> get _groups => {
    for (final g in ((widget.data['groups'] as List?) ?? []).cast<Map>())
      g['name'] as String: g,
  };

  String _num(Object? v) => '$v'.replaceAll('.', ',');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final changed = {
      for (final w in _weights)
        if (_wanted[w['key']] != null && _wanted[w['key']] != w['level'])
          w['key'] as String: _wanted[w['key']]!,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Profil (poids du livre)', style: theme.textTheme.titleSmall),
        for (final w in _weights)
          Builder(
            builder: (_) {
              final group = _groups[w['group']];
              final levels = ((group?['levels'] as List?) ?? []).cast<Map>();
              final current = _wanted[w['key']] ?? w['level'] as String?;
              final level = levels
                  .where((l) => l['name'] == current)
                  .firstOrNull;
              final isChanged = changed.containsKey(w['key']);
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: Tooltip(
                        message: '${group?['doc'] ?? ''}',
                        triggerMode: TooltipTriggerMode.tap,
                        showDuration: const Duration(seconds: 8),
                        child: Text(
                          '${w['key']}',
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontWeight: isChanged ? FontWeight.bold : null,
                            color: isChanged ? scheme.primary : null,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: levels.isEmpty || current == null
                          ? Text('${w['level'] ?? w['value']} (non modifiable)')
                          : Tooltip(
                              message: '${level?['doc'] ?? ''}',
                              child: DropdownButton<String>(
                                isExpanded: true,
                                value: current,
                                onChanged: _busy
                                    ? null
                                    : (v) => setState(
                                        () => _wanted[w['key'] as String] = v!,
                                      ),
                                items: [
                                  for (final l in levels)
                                    DropdownMenuItem(
                                      value: l['name'] as String,
                                      child: Text(
                                        '${l['name']} (${_num(l['value'])})',
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                    ),
                  ],
                ),
              );
            },
          ),
        if (changed.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => setState(_wanted.clear),
                  child: const Text('Tout annuler'),
                ),
                FilledButton.icon(
                  icon: const Icon(Icons.send),
                  label: Text('Demander ce changement (${changed.length})'),
                  onPressed: _busy
                      ? null
                      : () async {
                          setState(() => _busy = true);
                          final ok = await _demander(
                            context,
                            {
                              'leekId': widget.leekId,
                              'kind': 'profil',
                              'weights': changed,
                            },
                            changed.entries
                                .map((e) => '${e.key} → ${e.value}')
                                .join('\n'),
                          );
                          if (!mounted) return;
                          setState(() {
                            _busy = false;
                            if (ok) _wanted.clear();
                          });
                          if (ok) widget.onSent();
                        },
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Répliques d'un tableau de `Speeches.ts` : ajouter, modifier, supprimer une ligne, ou demander un texte
/// thématique de x lignes à Claude (à ajouter ou à mettre à la place), puis demander le changement.
class _Repliques extends StatefulWidget {
  const _Repliques({
    required this.leekId,
    required this.leekName,
    required this.data,
    required this.onSent,
  });
  final int leekId;
  final String leekName;
  final Map<String, dynamic> data;
  final VoidCallback onSent;

  @override
  State<_Repliques> createState() => _RepliquesState();
}

class _RepliquesState extends State<_Repliques> {
  String? _array;

  /// Lignes en cours d'édition, par tableau ; absent : celles du dépôt.
  final _edited = <String, List<String>>{};
  bool _busy = false;

  List<Map> get _speeches =>
      ((widget.data['speeches'] as List?) ?? []).cast<Map>();
  Map get _sp =>
      _speeches.where((s) => s['name'] == _array).firstOrNull ??
      _speeches.first;
  List<String> get _original =>
      ((_sp['lines'] as List?) ?? []).map((l) => '$l').toList();
  List<String> get _lines => _edited[_sp['name']] ?? _original;

  void _set(List<String> lines) =>
      setState(() => _edited[_sp['name'] as String] = lines);

  Future<String?> _editLine(String initial) async {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(initial.isEmpty ? 'Nouvelle réplique' : 'Modifier'),
        content: TextField(
          controller: c,
          autofocus: true,
          maxLength: 200,
          maxLines: 3,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text.trim()),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _theme() async {
    final themeCtl = TextEditingController();
    final countCtl = TextEditingController(text: '5');
    var replace = false;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Texte thématique'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: themeCtl,
                maxLength: 300,
                decoration: InputDecoration(
                  labelText: 'Thème',
                  hintText:
                      'Par défaut : ${widget.leekName} et ses répliques existantes',
                ),
              ),
              TextField(
                controller: countCtl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Nombre de lignes (1 à 30)',
                ),
              ),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Ajouter')),
                  ButtonSegment(value: true, label: Text('Remplacer')),
                ],
                selected: {replace},
                onSelectionChanged: (s) => setD(() => replace = s.first),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Écrire'),
            ),
          ],
        ),
      ),
    );
    final count = int.tryParse(countCtl.text) ?? 0;
    if (go != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (count < 1 || count > 30) {
      messenger.showSnackBar(
        const SnackBar(content: Text('De 1 à 30 lignes.')),
      );
      return;
    }
    final ok = await confirmerAppelClaude(
      context,
      title: 'Écrire $count réplique(s) ?',
      body:
          'Envoie à Claude le nom du poireau, le moment (${_sp['label']}), le thème et les répliques existantes. '
          'Les lignes arrivent dans l\'éditeur : rien n\'est envoyé au dépôt avant « Demander ce changement ».',
      ok: 'Écrire',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      final r = await callServer('themedSpeech', {
        'leekId': widget.leekId,
        'array': _sp['name'],
        'count': count,
        'theme': themeCtl.text,
      }, const Duration(minutes: 2));
      final lines = ((r as Map)['lines'] as List).map((l) => '$l').toList();
      if (!mounted) return;
      _set(replace ? lines : [..._lines, ...lines]);
    } on ServerException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_speeches.isEmpty) {
      return const Text('Aucun tableau de répliques lisible dans Speeches.ts.');
    }
    final lines = _lines;
    final original = _original;
    final dirty = lines.join('\n') != original.join('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Répliques', style: theme.textTheme.titleSmall),
        DropdownButton<String>(
          isExpanded: true,
          value: _sp['name'] as String,
          onChanged: _busy ? null : (v) => setState(() => _array = v),
          items: [
            for (final s in _speeches)
              DropdownMenuItem(
                value: s['name'] as String,
                child: Text(
                  '${s['label']}${s['shared'] == true ? ' (commun à plusieurs poireaux)' : ''} · '
                  '${(s['lines'] as List).length} lignes',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        ),
        if (_sp['shared'] == true)
          Text(
            'Ce tableau est dit par plusieurs poireaux : un changement les touche tous.',
            style: TextStyle(color: scheme.error, fontSize: 12),
          ),
        for (final (i, l) in lines.indexed)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              l,
              style: original.contains(l)
                  ? null
                  : TextStyle(color: scheme.primary),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Modifier',
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  onPressed: _busy
                      ? null
                      : () async {
                          final v = await _editLine(l);
                          if (v != null && v.isNotEmpty) {
                            _set([...lines]..[i] = v);
                          }
                        },
                ),
                IconButton(
                  tooltip: 'Supprimer',
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: _busy || lines.length <= 1
                      ? null
                      : () => _set([...lines]..removeAt(i)),
                ),
              ],
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.end,
          children: [
            TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Ajouter une ligne'),
              onPressed: _busy || lines.length >= 60
                  ? null
                  : () async {
                      final v = await _editLine('');
                      if (v != null && v.isNotEmpty) _set([...lines, v]);
                    },
            ),
            TextButton.icon(
              icon: const Icon(Icons.auto_awesome),
              label: Text(_busy ? 'Écriture…' : 'Texte thématique…'),
              onPressed: _busy ? null : _theme,
            ),
            if (dirty) ...[
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() => _edited.remove(_sp['name'])),
                child: const Text('Tout annuler'),
              ),
              FilledButton.icon(
                icon: const Icon(Icons.send),
                label: const Text('Demander ce changement'),
                onPressed: _busy
                    ? null
                    : () async {
                        final added = lines
                            .where((l) => !original.contains(l))
                            .length;
                        final removed = original
                            .where((l) => !lines.contains(l))
                            .length;
                        setState(() => _busy = true);
                        final name = _sp['name'] as String;
                        final ok = await _demander(
                          context,
                          {
                            'leekId': widget.leekId,
                            'kind': 'speech',
                            'array': name,
                            'lines': lines,
                          },
                          '${_sp['label']} : $added ligne(s) ajoutée(s) ou modifiée(s), $removed retirée(s).',
                        );
                        if (!mounted) return;
                        setState(() {
                          _busy = false;
                          if (ok) _edited.remove(name);
                        });
                        if (ok) widget.onSent();
                      },
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// Demandes déjà ouvertes pour ce poireau (`aiRequests`), la plus récente en premier.
class _Demandes extends StatelessWidget {
  const _Demandes({required this.leekId});
  final int leekId;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: mine('aiRequests').where('leekId', isEqualTo: leekId).snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur('Demandes illisibles.', detail: snap.error);
      }
      final docs = [...?snap.data?.docs]
        ..sort(
          (a, b) =>
              ((b.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ??
                      0)
                  .compareTo(
                    (a.data()['createdAt'] as Timestamp?)
                            ?.millisecondsSinceEpoch ??
                        0,
                  ),
        );
      if (docs.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Demandes ouvertes',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          for (final d in docs.take(10))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: SelectableText(
                '#${d.data()['issueNumber']} · ${d.data()['title']}\n${d.data()['issueUrl']}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      );
    },
  );
}
