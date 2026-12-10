import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/deploiement/textes.dart';

/// Secondes depuis 1970 d'une date locale (comme `publishedAt`).
int secondes(DateTime d) => d.millisecondsSinceEpoch ~/ 1000;

Map compte(String name, {int? numero, String? commit, Map? dep}) => {
  'farmerId': name.hashCode,
  'name': name,
  'numero': numero,
  'commit': commit,
  'sha7': commit?.substring(0, 7),
  'deploiementHq': dep,
};

void main() {
  group('résumé de ce qui est en ligne', () {
    test('même version partout : une ligne', () {
      expect(
        resumeEnLigne([
          compte('A', numero: 43, commit: 'abcdef0123'),
          compte('B', numero: 43, commit: 'abcdef0123'),
          compte('C', numero: 43, commit: 'abcdef0123'),
        ]),
        'Version 43 sur 3 comptes',
      );
    });

    test('même commit sans numéro : résumé par le commit', () {
      expect(
        resumeEnLigne([
          compte('A', commit: 'abcdef0123'),
          compte('B', commit: 'abcdef0123'),
        ]),
        'Commit abcdef0 sur 2 comptes',
      );
    });

    test('écart, compte inconnu, déploiement HQ inachevé ou compte seul : pas de résumé', () {
      expect(
        resumeEnLigne([
          compte('A', numero: 43, commit: 'abcdef0123'),
          compte('B', numero: 42, commit: '1234567890'),
        ]),
        isNull,
      );
      expect(resumeEnLigne([compte('A'), compte('B')]), isNull);
      expect(
        resumeEnLigne([
          compte('A', numero: 43, commit: 'abcdef0123'),
          compte(
            'B',
            numero: 43,
            commit: 'abcdef0123',
            dep: {'etat': 'échec', 'erreur': 'Session expirée'},
          ),
        ]),
        isNull,
      );
      expect(
        resumeEnLigne([compte('A', numero: 43, commit: 'abcdef0123')]),
        isNull,
      );
    });
  });

  group('origine d\'une mise en ligne', () {
    test('libellés en clair', () {
      expect(origineEnClair({'origin': 'hq'}), 'par HQ');
      expect(origineEnClair({'origin': 'workflow'}), 'par le workflow GitHub');
      expect(
        origineEnClair({
          'origin': 'ticket',
          'tickets': [12],
        }),
        'par le ticket #12',
      );
      expect(
        origineEnClair({
          'origin': 'ticket',
          'tickets': [12, 14],
        }),
        'par les tickets #12, #14',
      );
      expect(origineEnClair({'origin': 'ticket'}), 'par un ticket automatique');
      expect(origineEnClair({'origin': 'inconnu'}), 'origine inconnue');
      expect(origineEnClair({}), 'origine inconnue');
    });

    test('date, origine et auteur ; pas d\'auteur répété pour un ticket', () {
      final t = secondes(DateTime(2026, 12, 10, 14, 5));
      expect(
        miseEnLigne({
          'publishedAt': t,
          'origin': 'hq',
          'actor': 'eleveur@x.fr',
        }),
        'mise en ligne le 10/12 à 14:05 par HQ (eleveur@x.fr)',
      );
      expect(
        miseEnLigne({
          'publishedAt': t,
          'origin': 'ticket',
          'tickets': [12],
          'actor': 'Ticket automatique (profil)',
        }),
        'mise en ligne le 10/12 à 14:05 par le ticket #12',
      );
      expect(
        miseEnLigne({'origin': 'workflow'}),
        'mise en ligne à une date inconnue par le workflow GitHub',
      );
    });

    test('origines d\'une version publiée, sans doublon', () {
      expect(
        originesEnClair(['hq', 'workflow', 'hq']),
        'Mise en ligne par HQ et par le workflow GitHub',
      );
      expect(originesEnClair([]), 'Origine inconnue');
    });
  });

  test('contrôle du site', () {
    expect(libelleConformite({'etat': 'conforme'}), 'conforme');
    expect(
      libelleConformite({
        'etat': 'ecart',
        'annonce': {'numero': 41, 'commit': 'abc1234'},
      }),
      'écart : le site annonce la version 41 (abc1234)',
    );
    expect(
      libelleConformite({
        'etat': 'ecart',
        'annonce': {'numero': 41, 'commit': 'abc1234'},
        'deploiementEnCours': true,
      }),
      'écart : le site annonce la version 41 (abc1234) (déploiement en cours)',
    );
    expect(
      libelleConformite({
        'etat': 'illisible',
        'erreur': 'DEPLOYED.ts absent du site.',
      }),
      'illisible : DEPLOYED.ts absent du site.',
    );
  });

  group('confirmation d\'un redéploiement', () {
    test('même version remplacée partout', () {
      expect(
        texteConfirmationRedeploiement(43, [
          {
            'nom': 'A',
            'enLigne': {'numero': 45, 'commit': 'abc1234'},
          },
          {
            'nom': 'B',
            'enLigne': {'numero': 45, 'commit': 'abc1234'},
          },
          {
            'nom': 'C',
            'enLigne': {'numero': 45, 'commit': 'abc1234'},
          },
        ]),
        'Tu remplaces la version 45 par la version 43 sur A, B et C. '
        'Les IA plus récentes absentes de cette version restent sur Leek Wars.',
      );
    });

    test('versions différentes selon le compte', () {
      expect(
        texteConfirmationRedeploiement(43, [
          {
            'nom': 'A',
            'enLigne': {'numero': 45, 'commit': 'abc1234'},
          },
          {
            'nom': 'B',
            'enLigne': {'numero': null, 'commit': 'def5678'},
          },
          {'nom': 'C', 'enLigne': null},
        ]),
        'Tu remplaces la version 45 sur A, le commit def5678 sur B et une version inconnue sur C par la version 43. '
        'Les IA plus récentes absentes de cette version restent sur Leek Wars.',
      );
    });
  });

  test('message de fin d\'un déploiement', () {
    expect(
      messageFin({
        'numero': 43,
        'comptes': {
          '1': {'nom': 'A', 'etat': 'ok'},
          '2': {'nom': 'B', 'etat': 'en cours'},
        },
      }),
      isNull,
    );
    expect(
      messageFin({
        'numero': 43,
        'comptes': {
          '1': {'nom': 'A', 'etat': 'ok'},
          '2': {'nom': 'B', 'etat': 'ok'},
        },
      }),
      'Version 43 en ligne sur 2 comptes.',
    );
    expect(
      messageFin({
        'numero': 43,
        'comptes': {
          '1': {'nom': 'A', 'etat': 'ok'},
          '2': {'nom': 'B', 'etat': 'échec'},
        },
      }),
      'Version 43 en ligne sur 1 compte. Échec sur B.',
    );
  });
}
