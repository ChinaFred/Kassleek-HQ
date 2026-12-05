import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kassleek_hq/features/reglages/notes_version.dart';

void main() {
  test('notes de version lues depuis le JSON du build', () {
    String b64(String s) => base64Encode(utf8.encode(s));
    final n = notesVersion(
      b64(
        '[{"build":103,"date":"2026-12-05","text":"Écran « Stats », plus clair."},'
        '{"build":"x","text":"ignorée"}]',
      ),
    );
    expect(n.length, 1);
    expect(n.single.build, 103);
    expect(n.single.text, 'Écran « Stats », plus clair.');
    expect(notesVersion(''), isEmpty);
    expect(notesVersion('pas du json'), isEmpty);
  });
}
