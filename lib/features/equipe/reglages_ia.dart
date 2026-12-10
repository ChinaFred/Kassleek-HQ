import '../../core/icones.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/appel_claude.dart';
import '../../core/etats.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../optimisation/chiffres.dart' show dateFil;
import '../reglages/cle_claude_dialog.dart';
import '../reglages/menu_compte.dart';
import 'ticket_page.dart';

/// Page « IA de `nom` » (J11) : profil (poids du livre) et répliques de l'IA d'un poireau, lus à l'ouverture dans
/// le dépôt d'IA de l'éleveur (`leekAiSettings`). L'éleveur modifie dans l'app ; « Ouvrir n ticket(s) » ouvre
/// un ticket (issue GitHub) par changement dans le dépôt (`requestAiChange`) : rien n'est écrit dans le code.
/// Les changements du profil et des répliques sont gardés ici, pour une seule barre d'envoi en bas de l'écran.
class IaPoireauPage extends StatefulWidget {
  const IaPoireauPage({super.key, required this.leek});
  final Map<String, dynamic> leek;

  @override
  State<IaPoireauPage> createState() => _IaPoireauPageState();
}

class _IaPoireauPageState extends State<IaPoireauPage> {
  Map<String, dynamic>? _data;
  Object? _error;
  bool _loading = true;
  bool _busy = false;

  /// Profil : clé du poids → niveau voulu.
  final _wanted = <String, String>{};

  /// Répliques : nom du tableau → lignes voulues.
  final _edited = <String, List<String>>{};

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

  List<Map> get _weights => ((_data?['weights'] as List?) ?? []).cast();
  List<Map> get _speeches => ((_data?['speeches'] as List?) ?? []).cast();

  List<String> _original(String array) =>
      ((_speeches.where((s) => s['name'] == array).firstOrNull?['lines']
                  as List?) ??
              const [])
          .map((l) => '$l')
          .toList();

  /// Poids réellement changés : clé → niveau voulu.
  Map<String, String> get _poids => {
    for (final w in _weights)
      if (_wanted[w['key']] != null && _wanted[w['key']] != w['level'])
        w['key'] as String: _wanted[w['key']]!,
  };

  /// Tableaux de répliques réellement changés : nom → lignes voulues.
  Map<String, List<String>> get _tableaux => {
    for (final e in _edited.entries)
      if (e.value.join('\n') != _original(e.key).join('\n')) e.key: e.value,
  };

  void _toutAnnuler() => setState(() {
    _wanted.clear();
    _edited.clear();
  });

  /// Un ticket pour le profil, un par tableau de répliques changé, après une seule confirmation.
  Future<void> _envoyer() async {
    final poids = _poids;
    final tableaux = _tableaux;
    final demandes = <(String?, Map<String, dynamic>, String)>[
      if (poids.isNotEmpty)
        (
          null,
          {'leekId': _leekId, 'kind': 'profil', 'weights': poids},
          'Profil : ${poids.entries.map((e) => '${e.key} → ${e.value}').join(', ')}',
        ),
      for (final t in tableaux.entries)
        (
          t.key,
          {
            'leekId': _leekId,
            'kind': 'speech',
            'array': t.key,
            'lines': t.value,
          },
          _resumeTableau(t.key, t.value),
        ),
    ];
    if (demandes.isEmpty) return;
    setState(() => _busy = true);
    final ouverts = await demanderTickets(context, [
      for (final d in demandes) (d.$2, d.$3),
    ]);
    if (!mounted) return;
    setState(() {
      _busy = false;
      for (final i in ouverts) {
        final tableau = demandes[i].$1;
        if (tableau == null) {
          _wanted.clear();
        } else {
          _edited.remove(tableau);
        }
      }
    });
    if (ouverts.isNotEmpty) _load();
  }

  String _resumeTableau(String array, List<String> lines) {
    final original = _original(array);
    final added = lines.where((l) => !original.contains(l)).length;
    final removed = original.where((l) => !lines.contains(l)).length;
    final label =
        _speeches.where((s) => s['name'] == array).firstOrNull?['label'] ??
        array;
    return 'Répliques « $label » : $added ligne(s) ajoutée(s) ou modifiée(s), $removed retirée(s)';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final leek = widget.leek;
    final nPoids = _poids.length;
    final nTableaux = _tableaux.length;
    final n = nPoids + nTableaux;
    Widget section(String titre, Widget child) => Card(
      child: ExpansionTile(
        title: Text(titre),
        shape: const Border(),
        collapsedShape: const Border(),
        // Garde l'éditeur (tableau choisi, écriture en cours) quand la section se replie.
        maintainState: true,
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        children: [child],
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('IA de ${leek['name']}'),
            Text(
              '${leek['farmerName']}${leek['teamName'] == null ? '' : ' · équipe ${leek['teamName']}'}',
              style: theme.textTheme.bodySmall,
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Lus dans ton dépôt d\'IA ; un changement devient un ticket.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  if (_loading)
                    const EtatChargement(message: 'Lecture du dépôt d\'IA…')
                  else if (_error != null)
                    EtatErreur(
                      'Dépôt d\'IA illisible.',
                      detail: _error,
                      onRetry: _load,
                    )
                  else if (_data != null) ...[
                    Text(
                      '${_data!['repo']} · ${_data!['bookPath'] ?? 'aucun livre pour ce poireau'}',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                    if (_data!['bookPath'] != null)
                      section(
                        'Profil (poids du livre)${nPoids > 0 ? ' ($nPoids modifiés)' : ''}',
                        _Profil(
                          weights: _weights,
                          groups: ((_data!['groups'] as List?) ?? [])
                              .cast<Map>(),
                          wanted: _wanted,
                          busy: _busy,
                          onChanged: (key, level) =>
                              setState(() => _wanted[key] = level),
                        ),
                      ),
                    section(
                      'Répliques${nTableaux > 0 ? ' ($nTableaux tableaux modifiés)' : ''}',
                      _Repliques(
                        leekId: _leekId,
                        leekName: '${leek['name']}',
                        speeches: _speeches,
                        edited: _edited,
                        busy: _busy,
                        onSet: (array, lines) => setState(() {
                          if (lines == null ||
                              lines.join('\n') == _original(array).join('\n')) {
                            _edited.remove(array);
                          } else {
                            _edited[array] = lines;
                          }
                        }),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    'Tickets ouverts',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  _Tickets(leekId: _leekId),
                ],
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: n == 0
          ? null
          : Material(
              color: theme.colorScheme.surfaceContainer,
              elevation: 3,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      TextButton(
                        onPressed: _busy ? null : _toutAnnuler,
                        child: const Text('Tout annuler'),
                      ),
                      FilledButton.icon(
                        icon: _busy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(HqIcons.ticket),
                        label: Text(
                          n == 1 ? 'Ouvrir 1 ticket' : 'Ouvrir $n tickets',
                        ),
                        onPressed: _busy ? null : _envoyer,
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// Confirme puis ouvre un ticket par demande `(payload, résumé)` ; rend les indices des tickets ouverts. `note` :
/// texte proposé dans le champ « Note », modifiable avant l'envoi (conseil de profil de Claude).
Future<List<int>> demanderTickets(
  BuildContext context,
  List<(Map<String, dynamic>, String)> demandes, {
  String note = '',
}) async {
  final noteCtrl = TextEditingController(text: note);
  final un = demandes.length == 1;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(
        un ? 'Ouvrir un ticket ?' : 'Ouvrir ${demandes.length} tickets ?',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${demandes.map((d) => d.$2).join('\n')}\n\n'
            '${un ? 'Le ticket est ouvert' : 'Les tickets sont ouverts'} dans ton dépôt d\'IA. Le code ne change '
            'qu\'une fois le ticket traité et la version déployée.',
          ),
          const SizedBox(height: 8),
          TextField(
            controller: noteCtrl,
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
          child: Text(un ? 'Ouvrir le ticket' : 'Ouvrir les tickets'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return const [];
  final messenger = ScaffoldMessenger.of(context);
  final ouverts = <int>[];
  final numeros = <Object?>[];
  for (final (i, d) in demandes.indexed) {
    try {
      final r = await callServer('requestAiChange', {
        ...d.$1,
        'note': noteCtrl.text,
      });
      ouverts.add(i);
      numeros.add(r is Map ? r['number'] : '?');
    } on ServerException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('${d.$2} : ${e.message}')));
    } catch (e) {
      debugPrint('requestAiChange : $e');
      messenger.showSnackBar(
        SnackBar(content: Text('${d.$2} : envoi impossible, réessaie.')),
      );
    }
  }
  if (numeros.isNotEmpty) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          numeros.length == 1
              ? 'Ticket n° ${numeros.first} ouvert.'
              : 'Tickets n° ${numeros.join(', ')} ouverts.',
        ),
        duration: const Duration(seconds: 6),
      ),
    );
  }
  return ouverts;
}

/// Noms lisibles des poids du livre (`PlanWeights` de `BookObjective.ts`, dépôt d'IA) ; un poids inconnu garde sa clé.
const poidsLabels = {
  'attack': 'Attaque',
  'kill': 'Mise à mort',
  'defense': 'Défense',
  'shield': 'Bouclier',
  'selfHeal': 'Soin personnel',
  'allyHeal': 'Soin des alliés',
  'allyBoost': 'Renfort des alliés',
  'progress': 'Progrès',
  'survival': 'Survie',
};

/// Poids du profil, chacun avec ses niveaux nommés (`WeightLevels.ts`) et leur explication ; les poids changés sont
/// marqués. Une ligne par poids (libellé, niveau, phrase du niveau) ; un appui ouvre la feuille qui explique et où l'on choisit.
class _Profil extends StatelessWidget {
  const _Profil({
    required this.weights,
    required this.groups,
    required this.wanted,
    required this.busy,
    required this.onChanged,
  });
  final List<Map> weights;
  final List<Map> groups;
  final Map<String, String> wanted;
  final bool busy;
  final void Function(String key, String level) onChanged;

  static String _num(Object? v) => '$v'.replaceAll('.', ',');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final small = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final byName = {for (final g in groups) g['name']: g};
    if (weights.isEmpty) {
      return const Text('Aucun poids lisible dans le livre de ce poireau.');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final w in weights)
          Builder(
            builder: (_) {
              final key = w['key'] as String;
              final group = byName[w['group']];
              final levels = ((group?['levels'] as List?) ?? []).cast<Map>();
              final current = wanted[key] ?? w['level'] as String?;
              final level = levels
                  .where((l) => l['name'] == current)
                  .firstOrNull;
              final isChanged =
                  wanted[key] != null && wanted[key] != w['level'];
              final levelText = _texte(level);
              final label = poidsLabels[key] ?? key;
              final choix = levels.isNotEmpty && current != null;
              void ouvrir() => _explication(
                context,
                key: key,
                label: label,
                group: group,
                levels: levels,
                current: current,
                original: w['level'] as String?,
              );
              // Une ligne par poids : libellé, niveau et sa phrase ; un appui ouvre la feuille où l'on choisit.
              return ListTile(
                contentPadding: EdgeInsets.zero,
                enabled: choix && !busy,
                onTap: choix ? ouvrir : null,
                title: Text.rich(
                  TextSpan(
                    text: label,
                    children: [
                      TextSpan(
                        text: choix
                            ? ' · ${level?['name'] ?? current} (${_num(level?['value'])})'
                            : ' · ${w['level'] ?? w['value']} (aucun niveau nommé dans le dépôt)',
                        style: TextStyle(
                          fontWeight: FontWeight.normal,
                          color: isChanged ? scheme.primary : null,
                        ),
                      ),
                      if (isChanged) const TextSpan(text: ' · modifié'),
                    ],
                  ),
                  style: TextStyle(
                    fontWeight: isChanged ? FontWeight.bold : FontWeight.w500,
                    color: isChanged ? scheme.primary : null,
                  ),
                ),
                subtitle: levelText.isEmpty
                    ? null
                    : Text(levelText, style: small),
                trailing: choix ? const Icon(Icons.chevron_right) : null,
              );
            },
          ),
      ],
    );
  }

  /// Phrase pour l'éleveur (`@simple` du dépôt d'IA), sinon le texte technique.
  static String _texte(Map? m) {
    final simple = '${m?['simple'] ?? ''}'.trim();
    return simple.isNotEmpty ? simple : '${m?['doc'] ?? ''}'.trim();
  }

  /// Feuille d'explication d'un poids : ce qu'il règle, puis tous ses niveaux pour les comparer ; toucher un niveau
  /// le choisit. « Détails techniques » : le paragraphe technique du poids.
  void _explication(
    BuildContext context, {
    required String key,
    required String label,
    required Map? group,
    required List<Map> levels,
    required String? current,
    required String? original,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final small = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final groupDoc = '${group?['doc'] ?? ''}'.trim();
    final groupText = _texte(group);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.85,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Text(label, style: theme.textTheme.titleLarge),
              Text(key, style: small?.copyWith(fontFamily: 'monospace')),
              if (groupText.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(groupText),
              ],
              const SizedBox(height: 8),
              for (final l in levels)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  enabled: !busy && current != null,
                  leading: Icon(
                    l['name'] == current
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: l['name'] == current ? scheme.primary : null,
                  ),
                  title: Text(
                    '${l['name']} (${_num(l['value'])})'
                    '${l['name'] == original ? ' · dans le dépôt' : ''}',
                  ),
                  subtitle: _texte(l).isEmpty ? null : Text(_texte(l)),
                  selected: l['name'] == current,
                  onTap: () {
                    onChanged(key, l['name'] as String);
                    Navigator.pop(ctx);
                  },
                ),
              // Le paragraphe technique du poids seulement : les niveaux sont déjà décrits ci-dessus.
              if (groupDoc.isNotEmpty && '${group?['simple'] ?? ''}'.isNotEmpty)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Détails techniques'),
                  children: [Text(groupDoc, style: small)],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Répliques d'un tableau de `Speeches.ts` : ajouter, modifier, supprimer une ligne, ou demander un texte
/// thématique de x lignes à Claude (à ajouter ou à mettre à la place). Les lignes voulues sont gardées par la
/// page (`edited`, `onSet`), qui envoie le changement.
class _Repliques extends StatefulWidget {
  const _Repliques({
    required this.leekId,
    required this.leekName,
    required this.speeches,
    required this.edited,
    required this.busy,
    required this.onSet,
  });
  final int leekId;
  final String leekName;
  final List<Map> speeches;
  final Map<String, List<String>> edited;
  final bool busy;

  /// Nouvelles lignes d'un tableau ; null : revenir à celles du dépôt.
  final void Function(String array, List<String>? lines) onSet;

  @override
  State<_Repliques> createState() => _RepliquesState();
}

class _RepliquesState extends State<_Repliques> {
  String? _array;
  bool _writing = false;

  bool get _busy => widget.busy || _writing;
  List<Map> get _speeches => widget.speeches;
  Map get _sp =>
      _speeches.where((s) => s['name'] == _array).firstOrNull ??
      _speeches.first;
  List<String> get _original =>
      ((_sp['lines'] as List?) ?? []).map((l) => '$l').toList();
  List<String> get _lines => widget.edited[_sp['name']] ?? _original;

  void _set(List<String> lines) => widget.onSet(_sp['name'] as String, lines);

  /// Dernier brouillon de Claude pour ce poireau et ce tableau (`users/{uid}/speechDrafts`), rangé par `themedSpeech`.
  String? _brouillonCle;
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _brouillonFlux;
  Stream<DocumentSnapshot<Map<String, dynamic>>> _brouillon(String cle) {
    if (_brouillonCle != cle || _brouillonFlux == null) {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      _brouillonCle = cle;
      _brouillonFlux = FirebaseFirestore.instance
          .doc('users/$uid/speechDrafts/$cle')
          .snapshots();
    }
    return _brouillonFlux!;
  }

  /// Place les lignes de Claude dans l'éditeur, à la suite ou à la place ; 60 lignes au plus.
  void _placer(List<String> lines, bool replace) {
    final tout = replace ? lines : [..._lines, ...lines];
    if (tout.length > 60) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '60 lignes au plus : les lignes en trop sont ignorées.',
          ),
        ),
      );
    }
    _set(tout.take(60).toList());
  }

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
            child: const Text('Enregistrer la ligne'),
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
          'Les lignes arrivent dans l\'éditeur : rien n\'est envoyé au dépôt avant « Ouvrir … ticket ».',
      ok: 'Écrire',
    );
    if (!ok || !mounted) return;
    setState(() => _writing = true);
    try {
      final r = await callServer('themedSpeech', {
        'leekId': widget.leekId,
        'array': _sp['name'],
        'count': count,
        'theme': themeCtl.text,
        // Rangé avec le brouillon : « Reprendre » le place comme demandé ici.
        'mode': replace ? 'remplacer' : 'ajouter',
      }, const Duration(minutes: 2));
      final lines = ((r as Map)['lines'] as List).map((l) => '$l').toList();
      if (!mounted) return;
      _placer(lines, replace);
    } on ServerException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      debugPrint('themedSpeech : $e');
      messenger.showSnackBar(
        const SnackBar(content: Text('Réponse illisible, réessaie.')),
      );
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_speeches.isEmpty) {
      return const Text('Aucun tableau de répliques lisible dans Speeches.ts.');
    }
    final lines = _lines;
    final original = _original;
    final dirty = lines.join('\n') != original.join('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButton<String>(
          isExpanded: true,
          value: _sp['name'] as String,
          onChanged: _busy ? null : (v) => setState(() => _array = v),
          items: [
            for (final s in _speeches)
              DropdownMenuItem(
                value: s['name'] as String,
                child: Text(
                  '${widget.edited.containsKey(s['name']) ? '• ' : ''}${s['label']}'
                  '${s['shared'] == true ? ' (commun à plusieurs poireaux)' : ''} · '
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
        // Glisser la poignée (doigt ou souris) change l'ordre : il compte pour un récit, dit dans l'ordre.
        ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorderItem: (from, to) {
            if (_busy) return;
            final next = [...lines];
            next.insert(to, next.removeAt(from));
            _set(next);
          },
          children: [
            for (final (i, l) in lines.indexed)
              ListTile(
                key: ValueKey('$i|$l'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: ReorderableDragStartListener(
                  index: i,
                  enabled: !_busy,
                  child: Tooltip(
                    message: 'Glisser pour déplacer',
                    child: Icon(
                      Icons.drag_indicator,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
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
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.end,
          children: [
            if (dirty)
              TextButton(
                onPressed: _busy
                    ? null
                    : () => widget.onSet(_sp['name'] as String, null),
                child: const Text('Annuler ce tableau'),
              ),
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
            // Texte demandé avant l'arrivée sur l'écran (marqueur du serveur) : bouton désactivé jusqu'au brouillon.
            SuiviAppelClaude(
              cle: 'speech-${widget.leekId}-${_sp['name']}',
              builder: (_, appel) => TextButton.icon(
                icon: const Icon(HqIcons.claude),
                label: Text(
                  _writing
                      ? 'Écriture…'
                      : appel != null
                      ? 'Claude travaille encore…'
                      : 'Écrire avec Claude…',
                ),
                onPressed: _busy || appel != null ? null : _theme,
              ),
            ),
          ],
        ),
        _Brouillon(
          flux: _brouillon('${widget.leekId}-${_sp['name']}'),
          lignes: lines,
          busy: _busy,
          onReprendre: _placer,
        ),
      ],
    );
  }
}

/// « Reprendre le brouillon de Claude du … » : dernier texte de Claude pour ce tableau, tant qu'il n'est pas dans
/// l'éditeur et que le changement n'a pas été demandé (`requestAiChange` l'efface).
class _Brouillon extends StatelessWidget {
  const _Brouillon({
    required this.flux,
    required this.lignes,
    required this.busy,
    required this.onReprendre,
  });
  final Stream<DocumentSnapshot<Map<String, dynamic>>> flux;
  final List<String> lignes;
  final bool busy;
  final void Function(List<String> lines, bool replace) onReprendre;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: flux,
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur(
          'Lecture du brouillon de Claude impossible.',
          detail: snap.error,
        );
      }
      final d = snap.data?.data();
      final brouillon = [
        for (final l in (d?['lines'] as List?) ?? const []) '$l',
      ];
      if (brouillon.isEmpty || !brouillonEnAttente(brouillon, lignes)) {
        return const SizedBox.shrink();
      }
      final remplacer = d!['mode'] == 'remplacer';
      final date = (d['createdAt'] as Timestamp?)?.toDate().toLocal();
      final theme = '${d['theme'] ?? ''}';
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              icon: const Icon(HqIcons.claude),
              label: Text(
                'Reprendre le brouillon de Claude du ${dateFil(date, DateTime.now())}',
              ),
              onPressed: busy ? null : () => onReprendre(brouillon, remplacer),
            ),
            Text(
              '${brouillon.length} ligne(s)${theme.isEmpty ? '' : ' · thème : $theme'} · '
              '${remplacer ? 'à mettre à la place' : 'à ajouter'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      );
    },
  );
}

/// Brouillon de Claude pas encore repris : une de ses lignes manque dans l'éditeur.
bool brouillonEnAttente(List<String> brouillon, List<String> editeur) =>
    brouillon.any((l) => !editeur.contains(l));

/// Origine d'un ticket (`aiRequests.kind`) : écrit par `requestAiChange` ou par la revue des combats.
String _origine(Object? kind) => switch (kind) {
  'profil' => 'Profil',
  'speech' => 'Répliques',
  'revue-ia' => 'Revue des combats · code de l\'IA',
  'revue-profil' => 'Revue des combats · profil',
  final String k when k.startsWith('revue') => 'Revue des combats',
  _ => '$kind',
};

List<QueryDocumentSnapshot<Map<String, dynamic>>> _parDate(
  List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
) => [...docs]
  ..sort(
    (a, b) =>
        ((b.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0)
            .compareTo(
              (a.data()['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ??
                  0,
            ),
  );

/// Tickets déjà ouverts pour ce poireau (`aiRequests`), le plus récent en premier, avec leur état relu sur GitHub
/// (`syncTickets`, à l'ouverture) ; un appui ouvre la page du ticket. Indépendant de la lecture du dépôt.
class _Tickets extends StatefulWidget {
  const _Tickets({required this.leekId});
  final int leekId;

  @override
  State<_Tickets> createState() => _TicketsState();
}

class _TicketsState extends State<_Tickets> {
  int _essai = 0;
  String? _syncError;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  Future<void> _sync() async {
    try {
      await callServer('syncTickets');
      if (mounted) setState(() => _syncError = null);
    } on ServerException catch (e) {
      if (mounted) setState(() => _syncError = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    key: ValueKey(_essai),
    stream: mine('aiRequests')
        .where('leekId', isEqualTo: widget.leekId)
        .snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        return EtatErreur(
          'Tickets illisibles.',
          detail: snap.error,
          onRetry: () => setState(() => _essai++),
        );
      }
      if (!snap.hasData) return const EtatChargement();
      final docs = _parDate(snap.data!.docs);
      if (docs.isEmpty) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('Aucun ticket ouvert pour ce poireau.'),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_syncError != null)
            Text(
              'État des tickets non relu sur GitHub : $_syncError',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          for (final d in docs)
            Builder(
              builder: (_) {
                final t = d.data();
                final date = (t['createdAt'] as Timestamp?)?.toDate().toLocal();
                final (etat, couleur) = etatTicket(context, t);
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${t['title'] ?? ''}'),
                  subtitle: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: etat,
                          style: TextStyle(
                            color: couleur,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        TextSpan(
                          text:
                              ' · ${['n° ${t['issueNumber']}', _origine(t['kind']), if (date != null) '${date.day}/${date.month}/${date.year}'].join(' · ')}',
                        ),
                      ],
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => TicketPage(id: d.id)),
                  ),
                );
              },
            ),
        ],
      );
    },
  );
}

/// Résumé pour la fiche du poireau : nombre de tickets ouverts pour son IA.
class ResumeIa extends StatelessWidget {
  const ResumeIa({super.key, required this.leekId});
  final int leekId;

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: mine('aiRequests').where('leekId', isEqualTo: leekId).snapshots(),
    builder: (context, snap) {
      if (snap.hasError) {
        debugPrint('Résumé des tickets illisible : ${snap.error}');
        return Text(
          'Tickets illisibles : ouvre la page pour le détail.',
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        );
      }
      // Les tickets terminés (`FINAL` de functions/src/tickets.ts) ne comptent pas.
      const fini = {'applique', 'refuse', 'traite', 'ferme'};
      final n =
          snap.data?.docs
              .where((d) => !fini.contains(d.get('status')))
              .length ??
          0;
      return Text(
        n == 0
            ? 'Lu dans ton dépôt d\'IA'
            : 'Lu dans ton dépôt d\'IA · $n ticket${n > 1 ? 's' : ''} ouvert${n > 1 ? 's' : ''}',
      );
    },
  );
}
