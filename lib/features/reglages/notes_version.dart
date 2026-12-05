import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../core/update/release.dart';

/// Une note de version : build, date (AAAA-MM-JJ) et ce qui change, en une ou deux phrases.
typedef NoteVersion = ({int build, String date, String text});

/// Notes intégrées au build (`APP_RELEASE_NOTES`, JSON en base64), de la plus récente à la plus ancienne ; vide si
/// absentes ou illisibles.
List<NoteVersion> notesVersion([String base64Json = appReleaseNotes]) {
  if (base64Json.isEmpty) return const [];
  try {
    final brut = utf8.decode(base64Decode(base64Json));
    return [
      for (final n in jsonDecode(brut) as List)
        if (n is Map && n['build'] is int && n['text'] is String)
          (
            build: n['build'] as int,
            date: '${n['date'] ?? ''}',
            text: n['text'] as String,
          ),
    ];
  } on FormatException {
    return const [];
  }
}

/// Fenêtre « Nouveautés » ouverte depuis le numéro de version du menu du compte.
Future<void> showNotesVersion(BuildContext context) {
  final notes = notesVersion();
  final theme = Theme.of(context);
  String date(String d) {
    final p = d.split('-');
    return p.length == 3
        ? '${int.tryParse(p[2]) ?? p[2]}/${int.tryParse(p[1]) ?? p[1]}'
        : d;
  }

  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Nouveautés'),
      content: SizedBox(
        width: 480,
        child: notes.isEmpty
            ? const Text(
                'Les notes de version apparaissent dans les versions publiées.',
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(versionLabel, style: theme.textTheme.bodySmall),
                    for (final n in notes) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Build ${n.build} · ${date(n.date)}${n.build == appBuild ? ' · ta version' : ''}',
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(n.text),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Fermer'),
        ),
      ],
    ),
  );
}
