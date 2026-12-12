import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/access.dart';
import '../../core/server.dart';
import '../../core/theme.dart';
import '../deploiement/textes.dart';

/// « Sonde du moteur » (administrateur, ADR-005, jalon M1) : lance 8 tâches × 5 combats du moteur officiel de Leek Wars sur
/// Google Cloud (job Cloud Run `kassleek-moteur`) au commit en ligne d'un poireau, puis affiche les mesures que
/// `followEngineProbe` range dans `engineProbes/{id}` : combats rendus, durées, transpilation, mémoire, démarrage, vCPU-secondes,
/// coupures (au budget d'opérations, à l'horloge) et même graine rejouée. Invisible pour un membre.
class SondeMoteur extends StatelessWidget {
  const SondeMoteur({super.key});

  @override
  Widget build(BuildContext context) => FutureBuilder(
    // Jeton en cache : pas d'appel réseau, sauf s'il a expiré.
    future: FirebaseAuth.instance.currentUser?.getIdTokenResult(),
    builder: (context, snap) => snap.data?.claims?['admin'] == true
        ? const _Sonde()
        : const SizedBox.shrink(),
  );
}

class _Sonde extends StatefulWidget {
  const _Sonde();

  @override
  State<_Sonde> createState() => _SondeState();
}

class _SondeState extends State<_Sonde> {
  final _poireau = ValueNotifier<int?>(null);
  final _busy = ValueNotifier<bool>(false);
  final _erreur = ValueNotifier<String?>(null);
  late final _poireaux = mine('leeks').snapshots();
  // Sans orderBy : aucun index composite (filtre ownerUid seul), la plus récente est choisie ici.
  late final _sondes = mine('engineProbes').snapshots();

  Future<void> _lancer(
    int leekId,
    String nom, {
    bool controle = false,
    bool builds = false,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          builds
              ? 'Lancer la comparaison des builds ?'
              : controle
              ? 'Lancer le contrôle de la campagne ?'
              : 'Lancer la sonde du moteur ?',
        ),
        content: Text(
          builds
              ? '40 combats de $nom au commit en ligne, avec son IA actuelle : son build actuel, un build magie (toute la '
                    'force en magie, Lance-flammes, Double gun, Venin) et un build mixte (force et magie à parts égales), '
                    'contre Test_Soigneur aux mêmes graines, puis chaque variante en duel contre le build actuel. Rien '
                    'n\'est changé sur Leek Wars. Même coût et mêmes plafonds qu\'une sonde (moins de 1 \$).'
              : controle
              ? '40 combats de $nom au commit en ligne : 32 avec son profil actuel (16 contre son miroir, 16 contre '
                    'Test_Soigneur), puis 8 avec un profil plus offensif (attaque et avance au niveau au-dessus) '
                    'rejoués contre Test_Soigneur aux mêmes graines. Même coût et mêmes plafonds qu\'une sonde '
                    '(moins de 1 \$, une à la fois, 5 par jour).'
              : '40 combats de $nom (en miroir et contre Test_Offensif et Test_Tank) au commit en ligne, joués par le moteur '
                    'officiel sur Google Cloud : 8 tâches de 5 combats, 2 vCPU et 8 Gio chacune, 60 min au plus. '
                    'Facturé sur le projet Google (moins de 1 \$ par sonde). Une seule sonde à la fois, 5 par jour.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Lancer'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _busy.value = true;
    _erreur.value = null;
    try {
      // La Function lit le dépôt d'IA et prépare l'entrée avant de lancer le job : jusqu'à quelques minutes.
      await callServer('runEngineProbe', {
        'leekId': leekId,
        if (controle) 'mode': 'controle',
        if (builds) 'mode': 'builds',
      }, const Duration(minutes: 5));
    } on ServerException catch (e) {
      _erreur.value = e.texte;
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text('Sonde du moteur', style: theme.textTheme.titleLarge),
      subtitle: const Text(
        'Administrateur : 40 combats simulés sur Google Cloud, pour mesurer le moteur',
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StreamBuilder(
          stream: _poireaux,
          builder: (context, snap) {
            if (snap.hasError) {
              return Text(
                'Poireaux illisibles : ${snap.error}',
                style: TextStyle(color: theme.colorScheme.error),
              );
            }
            final docs = [...?snap.data?.docs]
              ..sort(
                (a, b) =>
                    '${a.data()['name']}'.compareTo('${b.data()['name']}'),
              );
            if (snap.data == null) return const LinearProgressIndicator();
            if (docs.isEmpty) {
              return const Text(
                'Aucun poireau : ajoute un compte, puis lance une synchro.',
              );
            }
            final noms = {
              for (final d in docs)
                (d.data()['id'] as num?)?.toInt() ?? int.tryParse(d.id) ?? 0:
                    '${d.data()['name']}',
            }..remove(0);
            return ValueListenableBuilder(
              valueListenable: _poireau,
              builder: (context, choisi, _) {
                final id =
                    choisi ??
                    noms.entries
                        .firstWhere(
                          (e) => e.value == 'GrosPoivreau',
                          orElse: () => noms.entries.firstWhere(
                            (e) => e.value == 'Kassbi',
                            orElse: () => noms.entries.first,
                          ),
                        )
                        .key;
                return Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DropdownButton<int>(
                      value: noms.containsKey(id) ? id : null,
                      items: [
                        for (final e in noms.entries)
                          DropdownMenuItem(value: e.key, child: Text(e.value)),
                      ],
                      onChanged: (v) => _poireau.value = v,
                    ),
                    ValueListenableBuilder(
                      valueListenable: _busy,
                      builder: (_, busy, _) => FilledButton.icon(
                        onPressed: busy || !noms.containsKey(id)
                            ? null
                            : () => _lancer(id, noms[id]!),
                        icon: const Icon(Icons.science_outlined),
                        label: Text(
                          busy
                              ? 'Préparation…'
                              : 'Lancer la sonde (40 combats)',
                        ),
                      ),
                    ),
                    ValueListenableBuilder(
                      valueListenable: _busy,
                      builder: (_, busy, _) => OutlinedButton.icon(
                        onPressed: busy || !noms.containsKey(id)
                            ? null
                            : () => _lancer(id, noms[id]!, controle: true),
                        icon: const Icon(Icons.tune),
                        label: const Text(
                          'Contrôle de la campagne (40 combats)',
                        ),
                      ),
                    ),
                    ValueListenableBuilder(
                      valueListenable: _busy,
                      builder: (_, busy, _) => OutlinedButton.icon(
                        onPressed: busy || !noms.containsKey(id)
                            ? null
                            : () => _lancer(id, noms[id]!, builds: true),
                        icon: const Icon(Icons.fitness_center),
                        label: const Text(
                          'Comparaison des builds (40 combats)',
                        ),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
        ValueListenableBuilder(
          valueListenable: _erreur,
          builder: (_, e, _) => e == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SelectableText(
                    e,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
        ),
        const SizedBox(height: 12),
        StreamBuilder(
          stream: _sondes,
          builder: (context, snap) {
            if (snap.hasError) {
              return Text(
                'Sondes illisibles : ${snap.error}',
                style: TextStyle(color: theme.colorScheme.error),
              );
            }
            if (snap.data == null) return const LinearProgressIndicator();
            // Les tournois ont leur propre carte (`tournoi_moteur.dart`).
            final docs =
                snap.data!.docs
                    .where((d) => d.data()['mode'] != 'tournoi')
                    .toList()
                  ..sort((a, b) {
                    final ta = a.data()['createdAt'],
                        tb = b.data()['createdAt'];
                    return tb is Timestamp && ta is Timestamp
                        ? tb.compareTo(ta)
                        : 0;
                  });
            if (docs.isEmpty) {
              return Text(
                'Aucune sonde lancée.',
                style: theme.textTheme.bodySmall,
              );
            }
            return _Resultat(docs.first.data());
          },
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Dernière sonde : état, puis mesures (provisoires tant qu'elle tourne).
class _Resultat extends StatelessWidget {
  const _Resultat(this.s);
  final Map<String, dynamic> s;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lw = LwColors.of(context);
    final status = s['status'];
    final m = s['mesures'] as Map? ?? const {};
    final d = (s['createdAt'] as Timestamp?)?.toDate();
    final enCours = status == 'preparation' || status == 'en_cours';
    final entete = [
      '${s['leekName'] ?? 'Poireau'}',
      if (s['sha7'] != null) 'commit ${s['sha7']}',
      if (d != null) 'lancée le ${jourHeure(d)}',
    ].join(' · ');
    final etat = switch (status) {
      'preparation' => 'Préparation (lecture du dépôt d\'IA)…',
      'en_cours' => 'En cours sur Cloud Run : chiffres provisoires.',
      'terminee' => 'Terminée.',
      'echec' => 'En échec.',
      _ => 'État inconnu ($status).',
    };
    final graine = m['memeGraine'] as Map? ?? const {};
    final bilan = m['bilan'] as Map? ?? const {};
    // Sondes d'avant le correctif de l'horloge (ADR-005) : coupures non distinguées, erreurs coupures comprises.
    final horloge = m['coupuresHorloge'] as num?;
    final garde = m['horlogeTourMs'] as num?;
    final controle = s['mode'] == 'controle';
    final c = s['controle'] as Map? ?? const {};
    final nonJoues = m['nonJoues'] as num? ?? 0;
    final marge = m['margePv'] as Map? ?? const {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          s['mode'] == 'builds'
              ? 'Dernière comparaison des builds'
              : controle
              ? 'Dernier contrôle de la campagne'
              : 'Dernière sonde',
          style: theme.textTheme.titleMedium,
        ),
        Text(entete, style: theme.textTheme.bodySmall),
        const SizedBox(height: 4),
        Text(
          etat,
          style: TextStyle(
            color: status == 'echec'
                ? lw.lossText
                : enCours
                ? lw.gold
                : lw.winText,
          ),
        ),
        if (enCours) ...[
          const SizedBox(height: 4),
          LinearProgressIndicator(
            value: (m['attendus'] as num? ?? 0) > 0
                ? (m['rendus'] as num? ?? 0) / (m['attendus'] as num)
                : null,
          ),
        ],
        if (s['error'] != null) ...[
          const SizedBox(height: 4),
          SelectableText(
            '${s['error']}',
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ],
        if (m.isNotEmpty) ...[
          const SizedBox(height: 8),
          _ligne(
            context,
            'Combats rendus',
            '${m['rendus']} sur ${m['attendus']} '
                '(${bilan['victoires'] ?? 0} V · ${bilan['defaites'] ?? 0} D · ${bilan['nuls'] ?? 0} N)',
          ),
          if (nonJoues > 0)
            _ligne(
              context,
              'Combats non joués (tâche arrêtée avant son délai)',
              '$nonJoues',
              alerte: true,
            ),
          if (marge['mediane'] is num)
            _ligne(
              context,
              'Marge de PV en fin de combat (nous − adversaire, en points)',
              'médiane ${_pts(marge['mediane'] as num)} · de ${_pts(marge['min'] as num)} à '
                  '${_pts(marge['max'] as num)} (n = ${marge['n']})',
            ),
          _ligne(
            context,
            'Durée d\'un combat (hors 1er de chaque tâche)',
            _etendue(m['dureeCombatMs']),
          ),
          _ligne(
            context,
            'Transpilation à froid (toutes les sources, avant le 1er combat)',
            '${_etendue(m['transpilationMs'])}'
                '${(m['echecsTranspilation'] ?? 0) > 0 ? ' · ${m['echecsTranspilation']} échec(s)' : ''}',
          ),
          _ligne(
            context,
            'Mémoire max d\'une tâche',
            m['memoireMaxMo'] == null ? '—' : '${m['memoireMaxMo']} Mo',
          ),
          if (m['memoireParCombatMo'] is num)
            _ligne(
              context,
              'Mémoire gagnée par combat joué (médiane des tâches)',
              '${m['memoireParCombatMo']} Mo',
            ),
          _ligne(
            context,
            'Démarrage d\'une tâche (lancement → conteneur)',
            _etendue(m['demarrageTacheMs']),
          ),
          _ligne(context, 'Démarrage de la JVM', _etendue(m['demarrageJvmMs'])),
          _ligne(
            context,
            'vCPU-secondes (estimées : durée × 2 vCPU)',
            '${m['vcpuSecondes'] ?? '—'}',
          ),
          if (horloge == null)
            _ligne(
              context,
              'Coupures too_much_ops (opérations et horloge non distinguées)',
              '${m['coupures'] ?? 0} (dans ${m['combatsCoupes'] ?? 0} combat(s))',
            )
          else ...[
            _ligne(
              context,
              'Coupures au budget d\'opérations (comme sur le site)',
              '${m['coupures'] ?? 0} (dans ${m['combatsCoupes'] ?? 0} combat(s))',
            ),
            _ligne(
              context,
              'Coupures à l\'horloge (banc trop lent ou IA bloquée : combat non fidèle)',
              '$horloge (dans ${m['combatsCoupesHorloge'] ?? 0} combat(s))',
              alerte: horloge > 0,
            ),
            _ligne(
              context,
              'Tour d\'IA le plus long',
              '${m['tourMaxMs'] is num ? _s(m['tourMaxMs'] as num) : '—'}'
                  '${garde != null ? ' (garde-fou : ${_s(garde)} par tour)' : ''}',
            ),
          ],
          _ligne(
            context,
            horloge == null
                ? 'Erreurs des IA (coupures comprises) · échecs du moteur'
                : 'Erreurs des IA (hors coupures) · échecs du moteur',
            '${m['erreursIA'] ?? 0} · ${m['echecsMoteur'] ?? 0}',
          ),
          if (!controle && s['mode'] != 'builds')
            _ligne(
              context,
              'Même graine deux fois → même résultat',
              switch (graine['verdict']) {
                true =>
                  'oui (${graine['identiques']} paire(s) sur ${graine['paires']})',
                false =>
                  'non (${graine['identiques']} identique(s) sur ${graine['comparees']} comparée(s))',
                _ =>
                  'pas encore comparé (${graine['comparees'] ?? 0} paire(s) sur ${graine['paires'] ?? 2})',
              },
            ),
        ],
        if (controle && c.isNotEmpty) ..._controle(context, c),
        if (s['builds'] is Map) ..._builds(context, s['builds'] as Map),
      ],
    );
  }

  /// Comparaison des builds : un bilan par build et par adversaire, puis chaque variante contre le build actuel à même graine.
  List<Widget> _builds(BuildContext context, Map b) {
    final details = {
      for (final v in (s['variantes'] as List? ?? const []))
        if (v is Map) '${v['nom']}': '${v['detail']}',
    };
    String nom(Object? v) => v == 'temoin' ? 'Build actuel' : 'Build $v';
    return [
      const SizedBox(height: 12),
      Text('Builds', style: Theme.of(context).textTheme.titleSmall),
      for (final e in details.entries)
        Text(
          '${e.key} : ${e.value}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      for (final g in (b['groupes'] as List? ?? const []))
        if (g is Map)
          _ligne(
            context,
            '${nom(g['variante'])} contre '
                '${g['adversaire'] == 'miroir' ? 'le build actuel' : g['adversaire']}',
            '${g['victoires'] ?? 0} V · ${g['defaites'] ?? 0} D · ${g['nuls'] ?? 0} N'
                '${g['margeMediane'] is num ? ' · marge ${_pts(g['margeMediane'] as num)}' : ''}'
                '${g['toursMedians'] is num ? ' · ${(g['toursMedians'] as num).round()} tours' : ''}',
          ),
      for (final p in (b['paires'] as List? ?? const []))
        if (p is Map && (p['comparees'] ?? 0) != 0)
          _ligne(
            context,
            '${nom(p['variante'])}, mêmes graines que le build actuel (soigneur)',
            'marge meilleure ${p['meilleures']}, moins bonne ${p['moinsBonnes']} sur ${p['comparees']}'
                '${p['ecartMoyen'] is num ? ' · écart moyen ${_pts(p['ecartMoyen'] as num)}' : ''}',
          ),
    ];
  }

  /// Contrôle de la campagne : profil actuel contre le miroir et le soigneur, variante contre le soigneur, paires.
  List<Widget> _controle(BuildContext context, Map c) {
    final g = c['groupes'] as Map? ?? const {};
    final mi = c['miroir'] as Map? ?? const {};
    final p = c['paires'] as Map? ?? const {};
    final v = s['variante'] as Map? ?? const {};
    final poids = (v['poids'] as Map? ?? const {}).entries
        .map(
          (e) =>
              '${e.key} ${(v['temoin'] as Map?)?[e.key] ?? '?'} → ${e.value}',
        )
        .join(', ');
    String groupe(Object? x) {
      final e = x is Map ? x : const {};
      final marge = e['margeMediane'], tours = e['toursMedians'];
      return '${e['victoires'] ?? 0} V · ${e['defaites'] ?? 0} D · ${e['nuls'] ?? 0} N'
          '${marge is num ? ' · marge ${_pts(marge)}' : ''}'
          '${tours is num ? ' · ${tours.round()} tours' : ''}';
    }

    return [
      const SizedBox(height: 12),
      Text('Profils', style: Theme.of(context).textTheme.titleSmall),
      _ligne(
        context,
        'Profil actuel contre son miroir',
        groupe(g['temoinMiroir']),
      ),
      _ligne(
        context,
        'Camp qui joue en premier, en miroir (bruit de fond)',
        '${mi['camp1'] ?? 0} victoire(s) sur ${mi['decides'] ?? 0} combat(s) décidé(s)',
      ),
      _ligne(
        context,
        'Profil actuel contre Test_Soigneur',
        groupe(g['temoinSoigneur']),
      ),
      _ligne(
        context,
        'Plus offensif contre Test_Soigneur${poids.isEmpty ? '' : ' ($poids)'}',
        groupe(g['varianteSoigneur']),
      ),
      _ligne(
        context,
        'Plus offensif, mêmes graines que le profil actuel',
        (p['comparees'] ?? 0) == 0
            ? 'pas encore comparé'
            : '${p['differents']} combat(s) différent(s) sur ${p['comparees']} · marge meilleure '
                  '${p['meilleures']}, moins bonne ${p['moinsBonnes']}, égale ${p['egales']}'
                  '${p['ecartMoyen'] is num ? ' · écart moyen ${_pts(p['ecartMoyen'] as num)}' : ''}',
      ),
    ];
  }

  static Widget _ligne(
    BuildContext context,
    String label,
    String valeur, {
    bool alerte = false,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 3, child: Text(label)),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: Text(
            valeur,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: alerte ? LwColors.of(context).lossText : null,
            ),
          ),
        ),
      ],
    ),
  );

  /// « médiane 12,3 s · max 40,1 s (n = 36) » d'une étendue en millisecondes rangée par le serveur.
  static String _etendue(Object? v) {
    final e = v is Map ? v : const {};
    final med = e['mediane'], max = e['max'];
    if (med is! num || max is! num) return '—';
    return 'médiane ${_s(med)} · max ${_s(max)} (n = ${e['n']})';
  }

  /// « +42,5 » : marge signée, en points de pourcentage.
  static String _pts(num v) =>
      '${v > 0 ? '+' : ''}${v.toStringAsFixed(1).replaceAll('.', ',')}';

  static String _s(num ms) =>
      '${(ms / 1000).toStringAsFixed(1).replaceAll('.', ',')} s';
}
