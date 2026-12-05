import 'package:material_ui/material_ui.dart';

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

  bool get _solo => widget.target['kind'] == 'solo';

  @override
  void initState() {
    super.initState();
    _chargerIas();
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
        'bot': _solo ? _bot : null,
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
              'Gratuits, hors classement, contre les robots de Leek Wars.',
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
                    selected: _bot == null,
                    onSelected: (_) => setState(() => _bot = null),
                  ),
                  for (final r in robots.entries)
                    ChoiceChip(
                      label: Text(r.value),
                      selected: _bot == r.key,
                      onSelected: (_) => setState(() => _bot = r.key),
                    ),
                ],
              )
            else
              const Text('Robots tirés au hasard, autant que tes poireaux.'),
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
            if (_ais == null)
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
              titre('IA des robots'),
              DropdownButtonFormField<String>(
                initialValue: _botAi,
                isExpanded: true,
                onChanged: (v) => setState(() => _botAi = v ?? 'lambda'),
                items: [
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
                _botAi.startsWith('Tests/')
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
