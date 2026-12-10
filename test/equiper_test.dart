import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/equipe/caracteristiques.dart';
import 'package:kassleek_hq/features/equipe/equiper.dart';

void main() {
  final leek = {
    'weapons': [
      {'id': 900, 'template': 37},
      {'id': 901, 'template': 45},
    ],
    'chips': [
      {'id': 902, 'template': 4},
    ],
    'maxWeapons': 2,
    'maxChips': 6,
  };
  final account = {
    'inventory': {
      'weapons': [
        {'id': 10, 'template': 60, 'quantity': 2},
        {'id': 11, 'template': 60},
      ],
      'chips': <Map>[],
    },
  };

  group('état d\'un objet', () {
    test('porté par le poireau, même s\'il en reste en inventaire', () {
      expect(
        etatObjet(kind: 'weapon', item: 37, leek: leek, account: account),
        EtatObjet.porte,
      );
    });
    test('en inventaire, non porté', () {
      expect(
        etatObjet(kind: 'weapon', item: 60, leek: leek, account: account),
        EtatObjet.inventaire,
      );
      expect(quantiteEnInventaire(account, 'weapon', 60), 3);
    });
    test('ni porté ni en inventaire, genre distinct', () {
      expect(
        etatObjet(kind: 'chip', item: 60, leek: leek, account: account),
        EtatObjet.absent,
      );
      expect(
        etatObjet(kind: 'weapon', item: 60, leek: leek, account: null),
        EtatObjet.absent,
      );
    });
  });

  group('objet retiré annoncé', () {
    test('emplacements pleins et objet à remplacer porté', () {
      expect(retraitAnnonce(kind: 'weapon', replaces: 45, leek: leek), 45);
    });
    test('objet à remplacer qui n\'est plus porté', () {
      expect(retraitAnnonce(kind: 'weapon', replaces: 99, leek: leek), null);
    });
    test('place libre : le serveur ne retire rien', () {
      expect(retraitAnnonce(kind: 'chip', replaces: 4, leek: leek), null);
    });
    test('maximum inconnu : rien d\'annoncé', () {
      expect(
        retraitAnnonce(
          kind: 'weapon',
          replaces: 45,
          leek: {...leek, 'maxWeapons': null},
        ),
        null,
      );
    });
  });

  group('capital conseillé préparé', () {
    test('gains au prix des paliers, dans la limite du capital', () {
      final bonus = <String, int>{}, spent = <String, int>{};
      final refus = preparerCapital(
        {'strength': 10, 'tp': 1},
        (_) => 0,
        40,
        bonus,
        spent,
      );
      expect(refus, isEmpty);
      expect(bonus, {'strength': 10, 'tp': 1});
      expect(spent, {'strength': 5, 'tp': 30});
    });
    test(
      'capital insuffisant ou gain hors palier : refusé, le reste préparé',
      () {
        final bonus = <String, int>{}, spent = <String, int>{};
        final refus = preparerCapital(
          {'strength': 10, 'tp': 1, 'life': 5, 'luck': 2},
          (_) => 0,
          20,
          bonus,
          spent,
        );
        // +5 vie n'existe pas (paliers de 4), PT coûte 30 > 15 restants, « luck » inconnue.
        expect(refus, ['tp', 'life', 'luck']);
        expect(bonus, {'strength': 10});
        expect(spent, {'strength': 5});
      },
    );
  });
}
