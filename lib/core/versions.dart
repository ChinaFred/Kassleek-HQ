/// Libellé de la version d'IA d'un combat (`aiVersion`) : « version N (commit) » pour une publication numérotée
/// (Garden numérote depuis le 3 décembre 2026), sinon le commit court ; suivi de la ligne `Version:` du commit.
String versionIa(Map? v) {
  if (v == null || v['commit'] == null) return 'version inconnue';
  final n = v['number'];
  final head = n is num ? 'version $n (${v['commit']})' : '${v['commit']}';
  final text = v['version'] ?? v['subject'];
  return text == null ? head : '$head · $text';
}
