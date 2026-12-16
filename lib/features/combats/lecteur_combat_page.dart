import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../reglages/menu_compte.dart';
import '../../core/etats.dart';
import '../../core/icones.dart';
import '../../core/server.dart';
import 'lecteur_vue.dart';

/// Un combat rejoué par le lecteur officiel de Leek Wars (ADR-004), en plein écran. Le rapport (`fightForPlayer`)
/// est lu par HQ puis remis au lecteur ; lecteur muet ou absent : repli sur le combat ouvert sur Leek Wars.
class LecteurCombatPage extends StatefulWidget {
  const LecteurCombatPage(this.f, {super.key});

  /// Combat (combat de test `test: true`, combat du tournoi d'IA `tournoi: true`, combat d'un tournoi du jeu `jeu: true`) tel que la liste des combats le porte.
  final Map f;

  @override
  State<LecteurCombatPage> createState() => _LecteurCombatPageState();
}

class _LecteurCombatPageState extends State<LecteurCombatPage> {
  Map? _fight;
  Object? _error;
  bool _pret = false;
  bool _indisponible = false;

  /// Change à chaque « Réessayer » du lecteur : une nouvelle vue recharge la page du lecteur.
  int _essai = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _fight = null;
    });
    try {
      final r = await callServer('fightForPlayer', {
        'fightId': widget.f['id'],
        if (widget.f['test'] == true) 'test': true,
        if (widget.f['tournoi'] == true) 'tournoi': true,
        if (widget.f['jeu'] == true) 'jeu': true,
      });
      final fight = (r as Map?)?['fight'];
      if (fight is! Map) throw StateError('Réponse sans rapport de combat.');
      if (mounted) setState(() => _fight = fight);
    } catch (e) {
      // Journalisé par EtatErreur à l'affichage (et par callServer pour une erreur de la fonction).
      if (mounted) setState(() => _error = e);
    }
  }

  void _voirSurLeekWars() =>
      launchUrl(Uri.parse('https://leekwars.com/fight/${widget.f['id']}'));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Combat ${widget.f['id']}'),
        actions: const [MenuCompte()],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(child: _corps()),
            _credit(context),
          ],
        ),
      ),
    );
  }

  Widget _corps() {
    final fight = _fight;
    if (_error != null) {
      return EtatErreur(
        'Rapport du combat illisible.',
        detail: _error,
        onRetry: _load,
      );
    }
    if (fight == null) {
      return const EtatChargement(message: 'Chargement du combat…');
    }
    if (_indisponible) {
      return EtatVide(
        'Le lecteur de combat ne répond pas pour le moment.',
        icon: HqIcons.voirCombat,
        action: Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: () => setState(() {
                _indisponible = false;
                _pret = false;
                _essai++;
              }),
              icon: const Icon(HqIcons.reessayer),
              label: const Text('Réessayer'),
            ),
            FilledButton.icon(
              onPressed: _voirSurLeekWars,
              icon: const Icon(HqIcons.voirSurLeekWars),
              label: const Text('Voir sur Leek Wars'),
            ),
          ],
        ),
      );
    }
    return Stack(
      children: [
        Positioned.fill(
          child: VueLecteur(
            key: ValueKey(_essai),
            fight: fight,
            onPret: () {
              if (mounted) setState(() => _pret = true);
            },
            onIndisponible: () {
              if (mounted) setState(() => _indisponible = true);
            },
          ),
        ),
        if (!_pret) const LinearProgressIndicator(),
      ],
    );
  }

  Widget _credit(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              'Lecteur officiel de Leek Wars, sous licence GPL v3 —',
              style: style,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              textStyle: theme.textTheme.bodySmall,
            ),
            onPressed: () => launchUrl(Uri.parse(lecteurSources)),
            child: const Text('sources'),
          ),
        ],
      ),
    );
  }
}
