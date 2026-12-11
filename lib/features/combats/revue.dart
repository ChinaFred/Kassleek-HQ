import '../../core/icones.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/appel_claude.dart';
import '../../core/etats.dart';
import '../../core/pastilles.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../reglages/cle_claude_dialog.dart';
import 'releve.dart';

/// Revue par Claude des 50 derniers combats d'une version (J12) : bouton qui lance `reviewFights`, puis la dernière
/// revue rangée pour ce poireau et cette version (verdict, au plus 3 failles). Chaque faille porte l'avis de la passe
/// contradictoire ; seule une faille « confirmée » a le bouton de ticket, les autres sont des pistes à vérifier.
class RevueCombats extends StatefulWidget {
  const RevueCombats({
    super.key,
    required this.leekId,
    required this.leekName,
    required this.version,
  });
  final int leekId;
  final String leekName;
  final String version;

  @override
  State<RevueCombats> createState() => _RevueCombatsState();
}

class _RevueCombatsState extends State<RevueCombats> {
  bool _busy = false;
  int _essai = 0;
  final _opening = <String>{};

  /// Relevé des combats fait après la confirmation, avant l'appel à Claude.
  final _releve = Releve();

  @override
  void dispose() {
    _releve.dispose();
    super.dispose();
  }

  Future<void> _review() async {
    final ok = await confirmerAppelClaude(
      context,
      title: 'Revue des combats de ${widget.leekName} ?',
      body:
          'Envoie à Claude le bilan des 50 derniers combats de cette version, celui de la version précédente, le '
          'journal de l\'IA des 4 défaites les plus serrées, les vérifications calculées par le serveur et la fiche « avant '
          'de juger » de ton dépôt d\'IA. Puis un second appel cherche à réfuter chaque faille. Deux appels à réflexion '
          'élevée : trois à huit minutes. Seule une faille confirmée peut devenir un ticket.',
      ok: 'Lancer la revue par Claude',
    );
    if (!ok || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      // Derniers combats relevés d'abord ; un échec est affiché par le bandeau, la revue porte alors sur ceux rangés.
      await _releve.lancer({'leekId': widget.leekId});
      if (!mounted) return;
      await callServer('reviewFights', {
        'leekId': widget.leekId,
        'version': widget.version,
        'skipSync': true,
      }, const Duration(minutes: 16));
    } on ServerException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _issue(String reviewId, int index, String title) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ouvrir le ticket ?'),
        content: Text(
          '« $title » devient un ticket dans ton dépôt d\'IA, avec les faits, le travail demandé et les critères de fin.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Ouvrir le ticket'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _opening.add('$reviewId/$index'));
    try {
      final r = await callServer('reviewIssue', {
        'reviewId': reviewId,
        'index': index,
      });
      messenger.showSnackBar(
        SnackBar(content: Text('Issue n° ${(r as Map)['number']} ouverte.')),
      );
    } on ServerException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _opening.remove('$reviewId/$index'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Titre porté par le bloc replié de la page Versions.
        // Revue lancée avant l'arrivée sur l'écran (marqueur du serveur, un par poireau) : bouton désactivé, la revue
        // s'affiche à son arrivée.
        SuiviAppelClaude(
          cle: 'review-${widget.leekId}',
          builder: (_, appel) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Spacer(),
                  ListenableBuilder(
                    listenable: _releve,
                    builder: (_, _) => FilledButton.tonalIcon(
                      icon: const Icon(HqIcons.claude),
                      label: Text(
                        _busy && _releve.enCours
                            ? 'Relevé des combats…'
                            : _busy
                            ? 'Revue en cours…'
                            : appel != null
                            ? 'Claude travaille encore…'
                            : 'Lancer la revue par Claude',
                      ),
                      onPressed: _busy || appel != null ? null : _review,
                    ),
                  ),
                ],
              ),
              BandeauReleve(releve: _releve),
              if (_busy || appel != null)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: LinearProgressIndicator(),
                ),
            ],
          ),
        ),
        StreamBuilder(
          key: ValueKey(_essai),
          stream: mine('reviews')
              .where('leekId', isEqualTo: widget.leekId)
              .snapshots(),
          builder: (context, snap) {
            if (snap.hasError) {
              return EtatErreur(
                'Revues illisibles.',
                detail: snap.error,
                onRetry: () => setState(() => _essai++),
              );
            }
            final docs =
                [...?snap.data?.docs]
                    .where((d) => d.data()['version'] == widget.version)
                    .toList()
                  ..sort((a, b) => _ms(b.data()).compareTo(_ms(a.data())));
            if (docs.isEmpty) {
              return const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Aucune revue pour cette version.'),
              );
            }
            return _revue(context, docs.first.id, docs.first.data());
          },
        ),
      ],
    );
  }

  static int _ms(Map d) =>
      (d['createdAt'] as Timestamp?)?.millisecondsSinceEpoch ?? 0;

  Widget _revue(BuildContext context, String id, Map<String, dynamic> r) {
    final theme = Theme.of(context);
    final elo = (r['elo'] as Map?) ?? const {};
    final failles = ((r['failles'] as List?) ?? const []).cast<Map>();
    final issues = (r['issues'] as Map?) ?? const {};
    final date = (r['createdAt'] as Timestamp?)?.toDate();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                if (date != null)
                  'Revue du ${date.day}/${date.month} à ${date.hour}h${'${date.minute}'.padLeft(2, '0')}',
                '${r['withDetail']} combats analysés sur ${r['fights']}',
                'journal lu : ${(r['read'] as List?)?.length ?? 0} combats',
              ].join(' · '),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            Text(
              '${elo['observed']} victoires sur ${elo['n']} combats, on en attendait ${elo['expected']} d\'après le '
              'talent des adversaires. Un écart aussi grand arrive par hasard ${((elo['chance'] as num? ?? 1) * 100).round()} '
              'fois sur 100.',
            ),
            if (_avertissement(r) case final a?) ...[
              const SizedBox(height: 6),
              Text(a, style: theme.textTheme.bodySmall),
            ],
            const SizedBox(height: 6),
            SelectableText('${r['verdict'] ?? ''}'),
            for (final (i, f) in failles.indexed)
              _faille(context, id, i, f, issues['$i'] as String?),
          ],
        ),
      ),
    );
  }

  /// Ce qui manque à la revue : passe contradictoire échouée, fiche « avant de juger » absente du dépôt d'IA.
  static String? _avertissement(Map r) {
    final controle = r['controle'] as Map?;
    final fiche = r['fiche'] as String?;
    final texte = [
      if (controle?['etat'] == 'échec')
        'Passe contradictoire impossible (${controle?['raison']}) : aucune faille ne peut devenir un ticket.',
      if (fiche != null && fiche.startsWith('absente'))
        'Fiche « avant de juger » du dépôt d\'IA ${fiche.substring(8).trim()}.',
    ].join(' ');
    return texte.isEmpty ? null : texte;
  }

  Widget _faille(BuildContext context, String id, int i, Map f, String? issue) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lw = LwColors.of(context);
    final faits = ((f['faits'] as List?) ?? const []).cast<Map>();
    final controle = f['controle'] as Map?;
    final verdict = controle?['verdict'] as String?;
    final confirmee = verdict == 'confirmée';
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${i + 1}. ${f['titre']}', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              Pastille(
                f['couloir'] == 'profil' ? 'profil' : 'code de l\'IA',
                color: scheme.primary,
              ),
              Pastille(
                'priorité ${f['priorite']}',
                color: f['priorite'] == 'haute' ? lw.lossText : lw.draw,
              ),
              Pastille(
                'travail ${switch (f['taille']) {
                  'S' => 'petit',
                  'M' => 'moyen',
                  _ => 'gros',
                }}',
                color: scheme.onSurface,
              ),
              Pastille('${f['modele']}', color: scheme.onSurfaceVariant),
              Pastille(
                switch (verdict) {
                  'confirmée' => 'confirmée',
                  'infirmée' => 'infirmée',
                  null => 'non contrôlée',
                  _ => 'piste à vérifier',
                },
                color: confirmee
                    ? lw.winText
                    : verdict == 'infirmée'
                    ? lw.lossText
                    : lw.draw,
              ),
            ],
          ),
          if (!confirmee) ...[
            const SizedBox(height: 4),
            Text(
              verdict == null
                  ? 'Revue antérieure à la passe contradictoire : relance la revue pour pouvoir ouvrir un ticket.'
                  : '${verdict == 'infirmée' ? 'Infirmée' : 'Piste à vérifier'} : ${controle?['motif'] ?? ''}',
              style: theme.textTheme.bodySmall?.copyWith(
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
          if (confirmee && '${controle?['motif'] ?? ''}'.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Confirmée par la passe contradictoire : ${controle?['motif']}',
              style: theme.textTheme.bodySmall,
            ),
          ],
          if ('${controle?['ligne'] ?? ''}'.isNotEmpty)
            Text(
              'Ligne qui tranche : ${controle?['ligne']}',
              style: theme.textTheme.bodySmall,
            ),
          const SizedBox(height: 4),
          Text('Ce que ça coûte : ${f['pointsPerdus']}'),
          for (final x in faits)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '• ${x['texte']} (${x['nature']}, ${x['source']})',
                style: theme.textTheme.bodySmall,
              ),
            ),
          const SizedBox(height: 4),
          Text('Ce qu\'il faudrait faire : ${f['alternative']}'),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Ticket proposé'),
            children: [SelectableText('${f['ticket']}')],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: issue == 'en cours'
                ? const Text('Ouverture du ticket en cours…')
                : issue != null
                ? SelectableText(issue, style: theme.textTheme.bodySmall)
                : !confirmee
                ? const SizedBox.shrink()
                : OutlinedButton.icon(
                    icon: const Icon(HqIcons.ticket),
                    label: const Text('Ouvrir le ticket'),
                    onPressed: _opening.contains('$id/$i')
                        ? null
                        : () => _issue(id, i, '${f['titre']}'),
                  ),
          ),
        ],
      ),
    );
  }
}
