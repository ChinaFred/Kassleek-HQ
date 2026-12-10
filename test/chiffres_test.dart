import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/optimisation/chiffres.dart';

void main() {
  group('nombres au format français', () {
    test('virgule, une décimale, milliers séparés', () {
      expect(nombreFr(49.9), '49,9');
      expect(nombreFr(99.0), '99');
      expect(nombreFr(12500, decimales: 0), '12 500');
      expect(nombreFr(-3.25), '-3,3');
      expect(nombreFr(-0.04), '0');
      expect(nombreFr(0.333, decimales: 2), '0,33');
    });
  });

  group('chiffres d\'un conseil', () {
    test('absents ou illisibles : rien', () {
      expect(lireChiffres(null), isNull);
      expect(lireChiffres('x'), isNull);
    });

    test('gain d\'une arme achetée, avec effets non chiffrés', () {
      final c = lireChiffres({
        'source': 'dossier',
        'option': 'c1-1',
        'gains': {
          'soin': {'avant': 0, 'apres': 12, 'delta': 12, 'pct': null},
          'degats': {'avant': 49.9, 'apres': 99.5, 'delta': 49.6, 'pct': 99},
          'bouclierAbsolu': 'illisible',
        },
        'prix': 12500,
        'obtention': 'a-acheter',
        'perteNonChiffree': ['passif : Vol de vie', 3],
        'effetsNonChiffres': ['Recul de 2 cases'],
      })!;
      expect(lignesChiffres(c), [
        '+49,6 dégâts par tour (+99 %) : 49,9 → 99,5',
        '+12 soin par tour : 0 → 12',
        'Prix : 12 500 habs',
        'Non chiffré : Recul de 2 cases',
        'Perdu avec l\'objet retiré, non chiffré : passif : Vol de vie',
      ]);
    });

    test('perte, objet de l\'inventaire, champs de type inattendu', () {
      final c = lireChiffres({
        'gains': {
          'bouclierRelatif': {
            'avant': 20,
            'apres': 15,
            'delta': -5,
            'pct': -25,
          },
        },
        'prix': 0,
        'obtention': 'inventaire',
        'perteNonChiffree': 'pas une liste',
      })!;
      expect(lignesChiffres(c), [
        '-5 % de bouclier relatif par tour (-25 %) : 20 → 15',
        'Déjà dans l\'inventaire',
      ]);
    });

    test('capital sans gain chiffré : le dit, sans prix', () {
      final c = lireChiffres({
        'source': 'calcul',
        'gains': <String, Object>{},
        'prix': null,
        'obtention': null,
      })!;
      expect(lignesChiffres(c), ['Aucun gain chiffré au tour type.']);
    });
  });

  group('résumé du calcul d\'un fil', () {
    test('tour type, boucliers, échantillon, compatibilité', () {
      final d = lireDossier({
        'tourActuel': {
          'degats': 49.9,
          'soin': 0,
          'bouclierAbsolu': 0,
          'bouclierRelatif': 0,
          'pt': 10,
          'plans': {
            'degats': [
              {'objet': 'Pistolet', 'parTour': 1.5},
              {'objet': 'Éclair', 'parTour': 0.33},
              {'objet': 7},
            ],
          },
        },
        'boucliersAdverses': {
          'absolu': 12,
          'relatif': 4.5,
          'source': 'médiane des adversaires rencontrés',
        },
        'candidats': 8,
        'ecartes': '3 objets écartés : 3 niveau trop haut',
        'compatibilite': {
          'etat': 'lue',
          'detail': '12 effets, 1 objets exclus',
        },
        'combats': 12,
        'limites': ['Portée non modélisée.', null],
      })!;
      expect(lignesTour(d), [
        'Dégâts : 49,9 par tour · Pistolet ×1,5, Éclair ×0,33',
      ]);
      expect(d.pt, 10);
      expect(
        ligneBoucliers(d),
        'Boucliers des adversaires (médiane) : 12 absolu, 4,5 % relatif.',
      );
      expect(
        ligneCombats(d),
        'Combats : 12 avec l\'équipement actuel (échantillon fragile, moins de 20).',
      );
      expect(
        ligneCompat(d),
        'Compatibilité avec l\'IA : table lue (12 effets, 1 objets exclus).',
      );
      expect(d.limites, ['Portée non modélisée.']);
    });

    test('boucliers inconnus et champs absents', () {
      final d = lireDossier({
        'boucliersAdverses': {
          'absolu': 0,
          'relatif': 0,
          'source': 'inconnus : dégâts comptés sans bouclier adverse',
        },
        'combats': null,
      })!;
      expect(lignesTour(d), isEmpty);
      expect(
        ligneBoucliers(d),
        startsWith('Boucliers des adversaires : inconnus'),
      );
      expect(ligneCombats(d), 'Combats : aucun échantillon lisible.');
      expect(ligneCompat(d), isNull);
      expect(lireDossier(null), isNull);
    });
  });

  test('conseil de profil prêt pour le ticket, ou rien', () {
    final p = lireProfil({
      'leekId': 42,
      'kind': 'profil',
      'weights': {'attack': 'fort', 'kill': 3},
      'note': 'Attaque trop timide.',
    })!;
    expect(p.leekId, 42);
    expect(p.poids, {'attack': 'fort'});
    expect(p.note, 'Attaque trop timide.');
    expect(lireProfil({'leekId': 42, 'kind': 'profil', 'weights': {}}), isNull);
    expect(lireProfil({'kind': 'speech'}), isNull);
    expect(lireProfil(null), isNull);
  });

  test('raison du retrait sans identifiant d\'option', () {
    expect(
      raisonLisible(
        'option « c9-1 » absente du dossier : objet non chiffré par le serveur',
      ),
      'objet non chiffré par le serveur',
    );
    expect(
      raisonLisible(
        'cible incohérente avec l\'option c2-1 du dossier (Pistolet à la place de Hache)',
      ),
      'cible incohérente avec l\'objet chiffré par HQ (Pistolet à la place de Hache)',
    );
  });
}
