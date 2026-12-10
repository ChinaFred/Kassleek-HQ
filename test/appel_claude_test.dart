import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/core/appel_claude.dart';
import 'package:kassleek_hq/features/equipe/reglages_ia.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1000000);

  test('marqueur en cours avant son échéance, avec le fil attendu', () {
    final a = appelEnCours({
      'label': 'ce fil',
      'until': 1000001,
      'threadId': 'abc',
      'question': 'Pourquoi ?',
    }, now);
    expect(a, isNotNull);
    expect(a!.label, 'ce fil');
    expect(a.threadId, 'abc');
    expect(a.question, 'Pourquoi ?');
  });

  test('marqueur échu, absent ou sans échéance lisible : rien ne court', () {
    expect(appelEnCours({'until': 1000000}, now), isNull);
    expect(appelEnCours({'until': 1}, now), isNull);
    expect(appelEnCours(null, now), isNull);
    expect(appelEnCours({'label': 'x'}, now), isNull);
    expect(appelEnCours({'until': '9999999999999'}, now), isNull);
  });

  test('brouillon de répliques en attente tant qu\'une ligne manque', () {
    expect(brouillonEnAttente(['a', 'b'], ['x', 'a']), isTrue);
    expect(brouillonEnAttente(['a', 'b'], ['b', 'x', 'a']), isFalse);
  });
}
