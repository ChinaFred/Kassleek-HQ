import 'package:material_ui/material_ui.dart';

import '../../core/icones.dart';
import '../../core/theme.dart';
import '../equipe/reglages_ia.dart';
import 'chiffres.dart';

/// Chiffres du serveur sous le texte d'un conseil : un objectif par ligne, prix, effets non chiffrés. Absents : la
/// raison du serveur (`chiffresRaison`, ex. « équipement changé depuis ce conseil ») s'il en donne une, sinon rien.
class ChiffresConseil extends StatelessWidget {
  const ChiffresConseil(this.raw, {super.key, this.raison});
  final Object? raw;
  final Object? raison;

  @override
  Widget build(BuildContext context) {
    final c = lireChiffres(raw);
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    if (c == null) {
      final r = raison;
      return r is String && r.isNotEmpty
          ? Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Pas de chiffres de HQ : $r.', style: small),
            )
          : const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Chiffré par HQ',
            style: TextStyle(
              color: LwColors.of(context).greenText,
              fontSize: 12,
            ),
          ),
          for (final g in c.gains)
            Text(
              ligneGain(g),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          for (final l in lignesChiffres(c).skip(c.gains.length))
            Text(l, style: small),
        ],
      ),
    );
  }
}

/// « Sur quoi repose ce conseil », replié : tour type actuel, boucliers adverses, échantillon, candidats, objets
/// écartés, compatibilité avec l'IA et limites du calcul. Fil sans résumé (ancien) : rien.
class SurQuoiRepose extends StatelessWidget {
  const SurQuoiRepose(this.raw, {super.key});
  final Object? raw;

  @override
  Widget build(BuildContext context) {
    final d = lireDossier(raw);
    if (d == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final titre = theme.textTheme.labelLarge;
    final tour = lignesTour(d);
    final compat = ligneCompat(d);
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        title: Text(
          'Sur quoi repose ce conseil',
          style: theme.textTheme.titleSmall,
        ),
        children: [
          Text('Tour type actuel', style: titre),
          if (tour.isEmpty)
            const Text('Aucun effet chiffré avec l\'équipement porté.')
          else
            for (final l in tour) Text(l),
          if (d.pt != null) Text('Avec ${nombreFr(d.pt!)} PT par tour.'),
          const SizedBox(height: 8),
          Text(ligneBoucliers(d)),
          Text(ligneCombats(d)),
          if (d.candidats != null)
            Text('${d.candidats} objet(s) candidat(s) comparé(s).'),
          if (d.ecartes != null) Text(d.ecartes!),
          ?(compat == null ? null : Text(compat)),
          if (d.limites.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Limites du calcul', style: titre),
            for (final l in d.limites) Text('• $l'),
          ],
        ],
      ),
    );
  }
}

/// Conseil de profil de Claude : poids proposés et raison ; fil actif : bouton qui ouvre le ticket par le même
/// chemin que l'écran « IA » (`demanderTickets`). Conseil retiré par le serveur : sa raison, discrète.
/// Ticket déjà ouvert (`profilTicket`, rangé par `requestAiChange` dans le fil ou la réponse) : plus de bouton.
class ProfilConseilVue extends StatefulWidget {
  const ProfilConseilVue({
    super.key,
    required this.profil,
    required this.erreur,
    required this.actif,
    required this.adviceId,
    this.messageId,
    this.ticket,
  });
  final Object? profil;
  final Object? erreur;
  final bool actif;

  /// Fil du conseil, et réponse du fil qui le porte (null : conseil du premier appel).
  final String adviceId;
  final String? messageId;

  /// `profilTicket` rangé par le serveur : `{number, url}`.
  final Object? ticket;

  @override
  State<ProfilConseilVue> createState() => _ProfilConseilVueState();
}

class _ProfilConseilVueState extends State<ProfilConseilVue> {
  bool _busy = false;
  bool _ouvert = false;

  String _poids(ProfilConseil p) => p.poids.entries
      .map((e) => '${poidsLabels[e.key] ?? e.key} → ${e.value}')
      .join(', ');

  Future<void> _ouvrir(ProfilConseil p) async {
    setState(() => _busy = true);
    final ouverts = await demanderTickets(context, [
      (
        {
          'leekId': p.leekId,
          'kind': 'profil',
          'weights': p.poids,
          'adviceId': widget.adviceId,
          'messageId': ?widget.messageId,
        },
        'Profil : ${_poids(p)}',
      ),
    ], note: p.note);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _ouvert = ouverts.isNotEmpty;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = lireProfil(widget.profil);
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final erreur = widget.erreur is String ? widget.erreur as String : null;
    final ticket = widget.ticket is Map ? widget.ticket as Map : null;
    final ouvert = _ouvert || ticket != null;
    final numero = ticket?['number'];
    if (p == null) {
      return erreur == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Conseil de profil écarté par HQ : $erreur',
                style: small,
              ),
            );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Profil de l\'IA : ${_poids(p)}',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          if (p.note.isNotEmpty) Text(p.note),
          if (widget.actif)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: OutlinedButton.icon(
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(HqIcons.ticket),
                label: Text(
                  ouvert
                      ? 'Ticket de profil ouvert${numero is num ? ' (n° $numero)' : ''}'
                      : 'Ouvrir un ticket de profil',
                ),
                onPressed: _busy || ouvert ? null : () => _ouvrir(p),
              ),
            ),
        ],
      ),
    );
  }
}
