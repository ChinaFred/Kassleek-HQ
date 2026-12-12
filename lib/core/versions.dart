/// Libellé de la version d'IA d'un combat (`aiVersion`) : « version N (commit) » pour une publication numérotée
/// (Garden numérote depuis le 3 décembre 2026), sinon le commit court ; suivi de la ligne `Version:` du commit.
String versionIa(Map? v) {
  if (v == null || v['commit'] == null) return 'version inconnue';
  final n = v['number'];
  // Build (46.1) : profils ou répliques changés, même logique que la 46.
  final b = v['build'];
  final numero = n is num ? (b is num && b > 0 ? '$n.$b' : '$n') : null;
  final head = numero != null
      ? 'version $numero (${v['commit']})'
      : '${v['commit']}';
  final text = v['version'] ?? v['subject'];
  return text == null ? head : '$head · $text';
}
