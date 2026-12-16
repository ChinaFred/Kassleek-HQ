import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/combats/tournois_jeu.dart';

int secondes(DateTime d) => d.millisecondsSinceEpoch ~/ 1000;

void main() {
  test(
    'bilanTournois : tournois terminés seulement, moyenne et meilleur stade',
    () {
      final b = bilanTournois([
        {'wins': 2, 'done': true},
        {'wins': 4, 'done': true},
        {'wins': 1, 'done': false},
      ]);
      expect(b.n, 2);
      expect(b.moyenne, 3);
      expect(stadesTournoi[b.meilleur], 'Finale');
    },
  );

  test('tournoisDeLaPeriode : écarte les tournois anciens, garde tout sans période', () {
    final ici = DateTime(2026, 12, 16, 12);
    final lignes = [
      {'date': secondes(DateTime(2014, 10, 26))},
      {'date': secondes(DateTime(2026, 11, 10))},
      {'date': secondes(DateTime(2026, 12, 15))},
    ];
    expect(tournoisDeLaPeriode(lignes, ici, 30).length, 1);
    expect(tournoisDeLaPeriode(lignes, ici, null).length, 3);
  });

  test('dateTournoi et stadeCourt', () {
    final ici = DateTime(2026, 12, 16);
    expect(
      dateTournoi(secondes(DateTime(2026, 12, 15, 10)), maintenant: ici),
      '15/12',
    );
    expect(
      dateTournoi(secondes(DateTime(2014, 10, 26, 10)), maintenant: ici),
      '26/10/2014',
    );
    expect(stadeCourt({'wins': 4, 'done': true}), 'Finale');
    expect(stadeCourt({'wins': 5, 'done': true}), 'Gagné');
    expect(stadeCourt({'wins': 1, 'done': false}), 'En cours');
  });
}
