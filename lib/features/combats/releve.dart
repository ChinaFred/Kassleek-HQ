import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../core/icones.dart';
import '../../core/server.dart';

/// Relevé des combats sur Leek Wars (`syncFights`), partagé par le bilan des 50 combats, l'évolution des versions, la
/// revue par Claude, les recommandations, l'écran Statistiques et l'écran Combats : [Releve] appelle le serveur tant
/// qu'il reste du travail (`more`) et cumule les compteurs, [BandeauReleve] affiche l'avancement puis le résultat.

/// Appels au plus pour un relevé (40 s chacun au plus côté serveur) : au-delà, le bandeau dit qu'il en reste.
const _maxAppels = 10;

/// Bilan cumulé d'un relevé. `updated` s'additionne d'un appel à l'autre ; `listed` et `notReady` gardent le plus grand
/// (chaque appel relit l'historique) ; `running`, `throttled`, `more` et `lastSyncAt` sont ceux du dernier appel.
class BilanReleve {
  int appels = 0, listed = 0, updated = 0, running = 0, notReady = 0;
  bool throttled = false, more = false;

  /// Dernier relevé effectif (ms), null si un compte n'a jamais été relevé.
  int? lastSyncAt;

  /// Ce qui a échoué, en clair (message du serveur).
  String? error;

  void ajouter(Map r) {
    int n(String k) => (r[k] as num?)?.toInt() ?? 0;
    appels++;
    listed = max(listed, n('listed'));
    updated += n('updated');
    running = n('running');
    notReady = max(notReady, n('notReady'));
    throttled = r['throttled'] == true;
    more = r['more'] == true;
    lastSyncAt = (r['lastSyncAt'] as num?)?.toInt();
    final e = r['error'];
    if (e is String && e.isNotEmpty) error = e;
  }
}

String _pluriel(int n, String un, String plusieurs) =>
    '$n ${n > 1 ? plusieurs : un}';

/// Texte d'un relevé : en cours, bridé, fini ou en erreur.
String texteReleve(BilanReleve b, {required bool enCours}) {
  if (enCours) {
    return 'Relevé des combats sur Leek Wars…'
        '${b.appels > 0 ? ' ${b.updated} mis à jour' : ''}';
  }
  if (b.error != null) return b.error!;
  return [
    if (b.throttled)
      'Combats relevés il y a moins de 3 min'
    else
      _pluriel(b.listed, 'combat', 'combats'),
    if (!b.throttled || b.updated > 0) '${b.updated} mis à jour',
    if (b.running > 0) '${b.running} toujours en cours sur le serveur',
    if (b.notReady > 0)
      _pluriel(
        b.notReady,
        'journal pas encore prêt',
        'journaux pas encore prêts',
      ),
    if (b.more) 'd\'autres restent à relever',
  ].join(' · ');
}

/// Relevé des combats d'un périmètre : un seul à la fois, avancement notifié à chaque appel.
class Releve extends ChangeNotifier {
  bool enCours = false;

  /// Bilan du relevé en cours ou du dernier ; null avant le premier.
  BilanReleve? bilan;

  /// Périmètre du dernier relevé, écrit devant son bilan (« Compte X »), ou null.
  String? libelle;

  Future<BilanReleve>? _courant;
  bool _ferme = false;

  /// Relève les combats de `perimetre` (`{leekId}`, `{farmerIds}`, ou vide : tous les comptes). Un relevé déjà en cours
  /// est rendu tel quel. Ne lève pas : l'échec est dans `BilanReleve.error`.
  Future<BilanReleve> lancer([
    Map<String, dynamic> perimetre = const {},
    String? libelle,
  ]) => _courant ??= _relever(
    perimetre,
    libelle,
  ).whenComplete(() => _courant = null);

  Future<BilanReleve> _relever(
    Map<String, dynamic> perimetre,
    String? libelle,
  ) async {
    final b = BilanReleve();
    enCours = true;
    bilan = b;
    this.libelle = libelle;
    _notifier();
    try {
      for (var i = 0; i < _maxAppels && !_ferme; i++) {
        final r = await callServer(
          'syncFights',
          perimetre,
          const Duration(minutes: 3),
        );
        b.ajouter(r as Map);
        _notifier();
        if (!b.more || b.error != null) break;
      }
    } on ServerException catch (e) {
      // Déjà journalisée par callServer.
      b.error = e.message;
    } catch (e, s) {
      debugPrint('Relevé des combats impossible : $e\n$s');
      b.error = 'Relevé des combats impossible : $e';
    } finally {
      enCours = false;
      _notifier();
    }
    return b;
  }

  void _notifier() {
    if (!_ferme) notifyListeners();
  }

  @override
  void dispose() {
    _ferme = true;
    super.dispose();
  }
}

/// Ligne de fraîcheur des combats : avancement du relevé, puis son bilan avec « Actualiser », ou l'erreur avec
/// « Réessayer ». Sans `onActualiser`, pas de bouton (relevé fait avant un appel à Claude). Rien avant le premier relevé.
class BandeauReleve extends StatelessWidget {
  const BandeauReleve({super.key, required this.releve, this.onActualiser});
  final Releve releve;
  final VoidCallback? onActualiser;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: releve,
    builder: (context, _) {
      final b = releve.bilan;
      if (b == null) return const SizedBox.shrink();
      final scheme = Theme.of(context).colorScheme;
      final erreur = !releve.enCours && b.error != null;
      final texte = texteReleve(b, enCours: releve.enCours);
      final libelle = releve.libelle;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            if (releve.enCours) ...[
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                libelle == null ? texte : '$libelle · $texte',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: erreur ? scheme.error : scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (!releve.enCours && onActualiser != null)
              TextButton.icon(
                onPressed: onActualiser,
                icon: Icon(erreur ? HqIcons.reessayer : HqIcons.actualiser),
                label: Text(erreur ? 'Réessayer' : 'Actualiser'),
              ),
          ],
        ),
      );
    },
  );
}

/// Icône « Actualiser » qui tourne pendant un relevé (barre d'application de l'écran Combats).
class IconeReleve extends StatefulWidget {
  const IconeReleve({super.key, required this.tourne});
  final bool tourne;

  @override
  State<IconeReleve> createState() => _IconeReleveState();
}

class _IconeReleveState extends State<IconeReleve>
    with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  @override
  void initState() {
    super.initState();
    if (widget.tourne) _anim.repeat();
  }

  @override
  void didUpdateWidget(IconeReleve old) {
    super.didUpdateWidget(old);
    if (widget.tourne && !_anim.isAnimating) {
      _anim.repeat();
    } else if (!widget.tourne && _anim.isAnimating) {
      _anim
        ..stop()
        ..reset();
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RotationTransition(turns: _anim, child: const Icon(HqIcons.actualiser));
}
