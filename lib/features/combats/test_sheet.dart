import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';

import '../../core/server.dart';
import 'test_series_page.dart';

/// Robots de Leek Wars (id de poireau négatif), dans l'ordre du jeu.
const robots = {
  -1: 'Domingo',
  -2: 'Betalpha',
  -3: 'Tisma',
  -4: 'Guj',
  -5: 'Hachess',
  -6: 'Rex',
};

/// IA de bot du site, par niveau croissant (clé envoyée au serveur, nom affiché comme sur Leek Wars).
const botAiLabels = {
  'lambda': 'Lambda',
  'normal': 'Normal',
  'confirmed': 'Confirmé',
  'expert': 'Expert',
};

/// Nom affiché d'une IA de test (`Tests/Test_Tank.ts` → « Tank »).
String nomIaTest(String path) =>
    path.replaceAll(RegExp(r'^Tests/(Test_)?|\.ts$'), '').replaceAll('_', ' ');

/// Nom affiché de l'IA des robots : niveau du site, ou IA de test du dépôt.
String nomIaRobots(Object? v) => v is String && v.startsWith('Tests/')
    ? 'test ${nomIaTest(v)}'
    : botAiLabels[v] ?? 'Lambda';

/// Lance une série de combats de test (`startTestSeries`) et rend son id. Lève une [ServerException].
Future<String> lancerSerie(Map<String, dynamic> params) async {
  final r = await callServer('startTestSeries', params) as Map;
  return r['id'] as String;
}

/// Ouvre la feuille des combats de test pour une cible (`{'kind': 'solo', 'leekId'}`, `{'kind': 'farmer', 'farmerId'}`
/// ou `{'kind': 'team', 'farmerId', 'compositionId'}`), puis la page de la série lancée.
Future<void> ouvrirTest(
  BuildContext context, {
  required Map<String, dynamic> target,
  required String label,
}) async {
  final navigator = Navigator.of(context);
  final id = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => TestSheet(target: target, label: label),
  );
  if (id == null) return;
  navigator.push(
    MaterialPageRoute<void>(builder: (_) => TestSeriesPage(id: id)),
  );
}

/// Réglages d'une série de test : adversaire, nombre de combats, IA de notre poireau et des robots, graine.
class TestSheet extends StatefulWidget {
  const TestSheet({super.key, required this.target, required this.label});
  final Map<String, dynamic> target;
  final String label;

  @override
  State<TestSheet> createState() => _TestSheetState();
}

class _TestSheetState extends State<TestSheet> {
  /// Robot choisi en solo ; null = les six à tour de rôle.
  int? _bot;
  int _count = 10;
  String _botAi = 'lambda';
  bool _fixedSeed = false;
  final _seed = TextEditingController();
  bool _busy = false;
  String? _error;

  /// IA de test jouée par nos poireaux (`Tests/<fichier>.ts`) ; null : leur IA habituelle.
  String? _ai;

  /// IA de test du dépôt d'IA (`testAis`) ; null pendant la lecture, vide si aucune ou illisible.
  List<Map>? _ais;

  /// En solo : un autre de nos poireaux du même compte comme adversaire (id), à la place des robots.
  int? _opponent;

  /// Vrai si les réglages viennent de la dernière série de cette cible (une ligne le dit).
  bool _rappele = false;

  /// Vrai quand IA de test, adversaires et réglages rappelés sont lus : les listes déroulantes sont créées après.
  bool _pret = false;

  /// Poireaux du même compte que le poireau testé (adversaires possibles), lus dans Firestore.
  List<Map<String, dynamic>> _candidats = const [];

  bool get _solo => widget.target['kind'] == 'solo';

  @override
  void initState() {
    super.initState();
    _init();
  }

  /// IA de test et adversaires possibles d'abord, puis réglages de la dernière série de la même cible.
  Future<void> _init() async {
    await Future.wait([_chargerIas(), if (_solo) _chargerCandidats()]);
    await _rappel();
    if (mounted) setState(() => _pret = true);
  }

  /// Même cible : même poireau en solo, même compte en fermier, même composition en équipe.
  bool _memeCible(Map<String, dynamic> s) {
    final t = widget.target;
    if (s['kind'] != t['kind']) return false;
    return switch (t['kind']) {
      'solo' => s['leekId'] == t['leekId'],
      'farmer' => s['farmerId'] == t['farmerId'],
      _ => s['compositionId'] == t['compositionId'],
    };
  }

  /// Reprend les réglages de la dernière série de test de cette cible (adversaire, IA, nombre, graine), s'ils sont
  /// encore valables (IA de test toujours dans le dépôt, adversaire toujours sur le compte).
  Future<void> _rappel() async {
    try {
      final docs = (await mine(
        'testSeries',
      ).orderBy('createdAt', descending: true).limit(50).get()).docs;
      final s = docs.map((d) => d.data()).where(_memeCible).firstOrNull;
      if (s == null || !mounted) return;
      final o = Map<String, dynamic>.from((s['options'] as Map?) ?? {});
      final ias = {for (final a in _ais ?? const []) a['path']};
      final adversaires = {for (final l in _candidats) l['id']};
      setState(() {
        final n = (s['count'] as num?)?.toInt();
        if (const [1, 5, 10, 20].contains(n)) _count = n!;
        _opponent = adversaires.contains(o['opponent'])
            ? o['opponent'] as int
            : null;
        _bot = _opponent == null && robots.containsKey(o['bot'])
            ? o['bot'] as int
            : null;
        final botAi = o['botAi'];
        if (botAi is String &&
            (botAiLabels.containsKey(botAi) || ias.contains(botAi))) {
          _botAi = _opponent != null && !botAi.startsWith('Tests/')
              ? 'lambda'
              : botAi;
        }
        _ai = ias.contains(o['ai']) ? o['ai'] as String : null;
        if (o['seed'] is int) {
          _fixedSeed = true;
          _seed.text = '${o['seed']}';
        }
        _rappele = true;
      });
    } catch (e) {
      debugPrint('Réglages de la dernière série illisibles : $e');
    }
  }

  Future<void> _chargerCandidats() async {
    try {
      final id = widget.target['leekId'];
      final moi = (await FirebaseFirestore.instance.doc('leeks/$id').get())
          .data();
      if (moi == null) return;
      final docs = (await mine(
        'leeks',
      ).where('farmerId', isEqualTo: moi['farmerId']).get()).docs;
      final autres = [
        for (final d in docs)
          if (d.data()['id'] != moi['id']) d.data(),
      ]..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
      if (mounted) setState(() => _candidats = autres);
    } catch (e) {
      debugPrint('Poireaux du compte illisibles : $e');
    }
  }

  Future<void> _chargerIas() async {
    try {
      final r = await callServer('testAis') as Map;
      if (mounted) {
        setState(() => _ais = ((r['ais'] as List?) ?? []).cast<Map>());
      }
    } catch (e) {
      debugPrint('IA de test illisibles : $e');
      if (mounted) setState(() => _ais = const []);
    }
  }

  @override
  void dispose() {
    _seed.dispose();
    super.dispose();
  }

  int? get _seedValue {
    final v = int.tryParse(_seed.text.trim());
    return v != null && v >= 1 && v <= 2147483647 ? v : null;
  }

  Future<void> _lancer() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = await lancerSerie({
        ...widget.target,
        'count': _count,
        'bot': _solo && _opponent == null ? _bot : null,
        'opponent': _opponent,
        'botAi': _botAi,
        'seed': _fixedSeed ? _seedValue : null,
        'ai': _ai,
      });
      if (mounted) Navigator.pop(context, id);
    } on ServerException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final minutes = (_count * 6 / 60).ceil();
    final seedOk = !_fixedSeed || _seedValue != null;
    Widget titre(String t) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6),
      child: Text(t, style: theme.textTheme.titleSmall),
    );
    Widget aide(String t) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        t,
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    String docIa(String? path) =>
        '${(_ais ?? const []).where((a) => a['path'] == path).firstOrNull?['doc'] ?? ''}';
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Combats de test · ${widget.label}',
              style: theme.textTheme.titleLarge,
            ),
            Text(
              _rappele
                  ? 'Gratuits, hors classement. Réglages repris de ta dernière série sur ${widget.label}.'
                  : 'Gratuits, hors classement, contre les robots de Leek Wars.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            titre('Adversaire'),
            if (_solo)
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ChoiceChip(
                    label: const Text('Tous, à tour de rôle'),
                    selected: _opponent == null && _bot == null,
                    onSelected: (_) => setState(() {
                      _bot = null;
                      _opponent = null;
                    }),
                  ),
                  for (final r in robots.entries)
                    ChoiceChip(
                      label: Text(r.value),
                      selected: _opponent == null && _bot == r.key,
                      onSelected: (_) => setState(() {
                        _bot = r.key;
                        _opponent = null;
                      }),
                    ),
                  if (_candidats.isNotEmpty)
                    ChoiceChip(
                      label: const Text('Un de mes poireaux'),
                      selected: _opponent != null,
                      onSelected: (_) => setState(() {
                        _opponent = _candidats.first['id'] as int;
                        _bot = null;
                        // Contre un de nos poireaux : sa propre IA, ou une IA de test (pas un niveau du site).
                        if (!_botAi.startsWith('Tests/')) _botAi = 'lambda';
                      }),
                    ),
                ],
              )
            else
              const Text('Robots tirés au hasard, autant que tes poireaux.'),
            if (_opponent != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: DropdownButtonFormField<int>(
                  initialValue: _opponent,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Adversaire'),
                  onChanged: (v) => setState(() => _opponent = v),
                  items: [
                    for (final l in _candidats)
                      DropdownMenuItem(
                        value: l['id'] as int,
                        child: Text('${l['name']} · niv. ${l['level']}'),
                      ),
                  ],
                ),
              ),
            titre('Combien'),
            Wrap(
              spacing: 8,
              children: [
                for (final n in [1, 5, 10, 20])
                  ChoiceChip(
                    label: Text('$n'),
                    selected: _count == n,
                    onSelected: (_) => setState(() => _count = n),
                  ),
              ],
            ),
            titre('IA de ${_solo ? 'ton poireau' : 'tes poireaux'}'),
            if (!_pret || _ais == null)
              const LinearProgressIndicator()
            else ...[
              DropdownButtonFormField<String?>(
                initialValue: _ai,
                isExpanded: true,
                onChanged: (v) => setState(() => _ai = v),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Son IA (celle des combats classés)'),
                  ),
                  for (final a in _ais!)
                    DropdownMenuItem<String?>(
                      value: a['path'] as String,
                      child: Text(
                        'Test · ${a['name']}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
              aide(
                _ai == null
                    ? (_ais!.isEmpty
                          ? 'Aucune IA de test dans le dépôt d\'IA (dossier src/Tests) : le poireau joue son IA.'
                          : 'Le poireau joue l\'IA qui lui est assignée sur Leek Wars.')
                    : '${docIa(_ai)} Le temps du test seulement : son IA en classé ne change pas.',
              ),
              titre(
                _opponent != null ? 'IA de l\'adversaire' : 'IA des robots',
              ),
              DropdownButtonFormField<String>(
                key: ValueKey(_opponent != null),
                initialValue: _botAi,
                isExpanded: true,
                onChanged: (v) => setState(() => _botAi = v ?? 'lambda'),
                items: [
                  if (_opponent != null)
                    const DropdownMenuItem(
                      value: 'lambda',
                      child: Text('Son IA (celle des combats classés)'),
                    )
                  else
                    for (final e in botAiLabels.entries)
                      DropdownMenuItem(
                        value: e.key,
                        child: Text('Leek Wars · ${e.value}'),
                      ),
                  for (final a in _ais!)
                    DropdownMenuItem(
                      value: a['path'] as String,
                      child: Text(
                        'Test · ${a['name']}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
              aide(
                _opponent != null
                    ? (_botAi.startsWith('Tests/')
                          ? '${docIa(_botAi)} L\'adversaire joue cette IA de test ; tu auras les journaux des deux camps.'
                          : 'L\'adversaire joue son IA ; tu auras les journaux des deux camps.')
                    : _botAi.startsWith('Tests/')
                    ? '${docIa(_botAi)} Les robots jouent ton IA de test.'
                    : 'IA du site, du plus simple (Lambda) au plus fort (Expert).',
              ),
            ],
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              title: const Text('Options avancées'),
              children: [
                titre('Graine'),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('Au hasard'),
                      selected: !_fixedSeed,
                      onSelected: (_) => setState(() => _fixedSeed = false),
                    ),
                    ChoiceChip(
                      label: const Text('Fixe'),
                      selected: _fixedSeed,
                      onSelected: (_) => setState(() => _fixedSeed = true),
                    ),
                  ],
                ),
                if (_fixedSeed)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: TextField(
                      controller: _seed,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: 'Graine (entier de 1 à 2147483647)',
                        errorText: seedOk ? null : 'Entier de 1 à 2147483647',
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                Text(
                  'Même graine = même combat : pour comparer deux versions de l\'IA.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error!, style: TextStyle(color: scheme.error)),
              ),
            FilledButton(
              onPressed: _busy || !seedOk ? null : _lancer,
              child: Text(
                _busy
                    ? 'Lancement…'
                    : 'Lancer $_count combat${_count == 1 ? '' : 's'} de test (environ $minutes min)',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
