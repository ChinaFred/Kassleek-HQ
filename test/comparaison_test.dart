import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/comparaison.dart';

/// Résultat rangé par le serveur pour le combat 55193168 (sortie réelle du workflow « Rejeu d'un tour », validée par
/// `checkTurnReplay`) : Poireautecteur, 48 tours, divergents aux tours 3, 6, 8, 37 et 45, mémoire incertaine dès le tour 4.
final _fixture = File('test/fixtures/comparaison-55193168.json')
    .readAsStringSync();

void main() {
  test(
    'comparaison réelle : bilan, tours divergents, état incertain, limites',
    () {
      final c = lireComparaison(_fixture);
      expect(c.version, '01b9066');
      expect(c.poireaux, hasLength(1));
      final p = c.poireaux.single;
      expect(p.nom, 'Poireautecteur');
      expect(bilanComparaison(p), '43 tours identiques sur 48');
      expect(p.divergents.map((t) => t.tour), [3, 6, 8, 37, 45]);
      final t3 = p.divergents.first;
      expect(t3.joue.first, 'déplacement 81>44 (4 PM)');
      expect(t3.rejoue, hasLength(3));
      expect(t3.resume, startsWith('action 2 : joué « puce helmet'));
      expect(t3.incertain, isFalse);
      expect(
        ressourcesComparees(t3),
        'PT 5/10 joués, 2/10 rejoués · PM 4/4 joués, 4/4 rejoués',
      );
      expect(p.divergents[1].incertain, isTrue);
      expect(c.limites, hasLength(8));
      expect(c.toursOmis, isEmpty);
    },
  );

  test('comparaison tronquée : tours omis, total inconnu, singulier', () {
    final r = jsonDecode(_fixture) as Map<String, dynamic>;
    final p = (r['poireaux'] as List).single as Map;
    p['tours'] = [
      {
        'tour': 2,
        'etat': null,
        'joue': {'actions': [], 'pt': 0, 'pm': null},
        'rejoue': {'actions': [], 'pt': null, 'pm': null},
        'identique': true,
      },
      {
        'tour': 9,
        'etat': null,
        'joue': {'actions': [], 'pt': 3, 'pm': 1},
        'rejoue': {'actions': [], 'pt': 4, 'pm': 0},
        'identique': false,
      },
      {
        'tour': 10,
        'joue': {'actions': []},
        'rejoue': {'actions': []},
        'identique': null,
      },
    ];
    r['tronque'] = {
      'reductions': ['tours retirés'],
      'toursOmis': ['Poireautecteur:47', 'Poireautecteur:48'],
    };
    final c = lireComparaison(jsonEncode(r));
    final q = c.poireaux.single;
    expect(bilanComparaison(q), '1 tour identique sur 2');
    expect(
      ressourcesComparees(q.divergents.single),
      'PT 3 joués, 4 rejoués · PM 1 joués, 0 rejoués',
    );
    expect(c.toursOmis, hasLength(2));
  });

  test('comparaison illisible : erreur explicite', () {
    expect(() => lireComparaison('{"format":"x"}'), throwsFormatException);
    expect(() => lireComparaison('pas du json'), throwsFormatException);
  });
}
