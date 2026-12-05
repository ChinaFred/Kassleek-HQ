import 'package:material_ui/material_ui.dart';

/// Largeur à partir de laquelle un écran passe sur deux colonnes (et la navigation à gauche).
const largeurDeuxColonnes = 840.0;

/// Largeur maximale du contenu sur grand écran.
const largeurLectureMax = 1200.0;

/// Largeur à partir de laquelle le fil de questions à Claude s'ouvre en panneau à droite (écran Statistiques) ;
/// en dessous, il s'ouvre en page entière.
const largeurPanneauQuestions = 1200.0;

/// Largeur du panneau de questions à Claude sur grand écran.
const largeurPanneau = 400.0;

/// Couleurs propres à Leek Wars (habillage v3) : caractéristiques, résultats de combat, lignes zébrées, or.
@immutable
class LwColors extends ThemeExtension<LwColors> {
  const LwColors({
    required this.stats,
    required this.win,
    required this.winText,
    required this.loss,
    required this.lossText,
    required this.draw,
    required this.row,
    required this.gold,
    required this.greenText,
    required this.link,
  });

  /// Couleur de chaque caractéristique, par clé de `statLabels`.
  final Map<String, Color> stats;
  final Color win;
  final Color winText;
  final Color loss;
  final Color lossText;
  final Color draw;

  /// Fond d'une ligne sur deux.
  final Color row;
  final Color gold;
  final Color greenText;
  final Color link;

  Color get winBackground => win.withValues(alpha: 0.15);
  Color get lossBackground => loss.withValues(alpha: 0.15);
  Color get drawBackground => draw.withValues(alpha: 0.15);

  static LwColors of(BuildContext context) =>
      Theme.of(context).extension<LwColors>()!;

  /// Couleur d'une caractéristique ; texte secondaire pour une clé sans couleur propre (fréquence).
  Color stat(String key, ColorScheme scheme) =>
      stats[key] ?? scheme.onSurfaceVariant;

  /// Couleur vive, couleur de texte et fond teinté d'un résultat (`win`, `loss`, autre = nul).
  ({Color color, Color text, Color background}) result(Object? r) =>
      switch (r) {
        'win' => (color: win, text: winText, background: winBackground),
        'loss' => (color: loss, text: lossText, background: lossBackground),
        _ => (color: draw, text: draw, background: drawBackground),
      };

  @override
  LwColors copyWith({
    Map<String, Color>? stats,
    Color? win,
    Color? winText,
    Color? loss,
    Color? lossText,
    Color? draw,
    Color? row,
    Color? gold,
    Color? greenText,
    Color? link,
  }) => LwColors(
    stats: stats ?? this.stats,
    win: win ?? this.win,
    winText: winText ?? this.winText,
    loss: loss ?? this.loss,
    lossText: lossText ?? this.lossText,
    draw: draw ?? this.draw,
    row: row ?? this.row,
    gold: gold ?? this.gold,
    greenText: greenText ?? this.greenText,
    link: link ?? this.link,
  );

  @override
  LwColors lerp(LwColors? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return LwColors(
      stats: {
        for (final k in stats.keys)
          k: other.stats[k] == null ? stats[k]! : c(stats[k]!, other.stats[k]!),
      },
      win: c(win, other.win),
      winText: c(winText, other.winText),
      loss: c(loss, other.loss),
      lossText: c(lossText, other.lossText),
      draw: c(draw, other.draw),
      row: c(row, other.row),
      gold: c(gold, other.gold),
      greenText: c(greenText, other.greenText),
      link: c(link, other.link),
    );
  }
}

/// Thème clair : parchemin de l'habillage v3 de Leek Wars.
final ThemeData lwLightTheme = _build(
  brightness: Brightness.light,
  primary: const Color(0xFF1D8437),
  onPrimary: const Color(0xFFFFFFFF),
  scaffold: const Color(0xFFEFE9D6),
  surface: const Color(0xFFFBF7E8),
  header: const Color(0xFFF3EDD8),
  field: const Color(0xFFFFFCF0),
  onSurface: const Color(0xFF0E1410),
  onSurfaceVariant: const Color(0xFF4A5847),
  outline: const Color(0xFF0E1410).withValues(alpha: 0.32),
  outlineVariant: const Color(0xFF0E1410).withValues(alpha: 0.14),
  error: const Color(0xFFC2382A),
  lw: const LwColors(
    stats: {
      'life': Color(0xFFCE0000),
      'strength': Color(0xFF833100),
      'wisdom': Color(0xFF397300),
      'agility': Color(0xFF0064C2),
      'resistance': Color(0xFFBA3500),
      'science': Color(0xFF1140C4),
      'magic': Color(0xFFB500B3),
      'tp': Color(0xFFA04F00),
      'mp': Color(0xFF007600),
      'ram': Color(0xFFB600B0),
      'cores': Color(0xFF656565),
    },
    win: Color(0xFF1F8A3B),
    winText: Color(0xFF146128),
    loss: Color(0xFFC2382A),
    lossText: Color(0xFF8E2419),
    draw: Color(0xFF4A5847),
    row: Color(0xFFEFE8D0),
    gold: Color(0xFFB88A0E),
    greenText: Color(0xFF146128),
    link: Color(0xFF1A7AA0),
  ),
);

/// Thème sombre de l'habillage v3.
final ThemeData lwDarkTheme = _build(
  brightness: Brightness.dark,
  primary: const Color(0xFF7CFF6B),
  onPrimary: const Color(0xFF0B0F0B),
  scaffold: const Color(0xFF0B0F0B),
  surface: const Color(0xFF0E1316),
  header: const Color(0xFF11161A),
  field: const Color(0xFF0A0E10),
  onSurface: const Color(0xFFE8F0E6),
  onSurfaceVariant: const Color(0xFFA8B4A4),
  outline: const Color(0xFFFFFFFF).withValues(alpha: 0.16),
  outlineVariant: const Color(0xFFFFFFFF).withValues(alpha: 0.08),
  error: const Color(0xFFFF5040),
  lw: const LwColors(
    stats: {
      'life': Color(0xFFFF5555),
      'strength': Color(0xFFE76E26),
      'wisdom': Color(0xFF5EBE00),
      'agility': Color(0xFF1E93FF),
      'resistance': Color(0xFFFF5814),
      'science': Color(0xFF618CFF),
      'magic': Color(0xFFF13EEE),
      'tp': Color(0xFFFF7F01),
      'mp': Color(0xFF00A900),
      'ram': Color(0xFFFF0EF7),
      'cores': Color(0xFF919191),
    },
    win: Color(0xFF7CFF6B),
    winText: Color(0xFFA8E89C),
    loss: Color(0xFFFF5040),
    lossText: Color(0xFFFFB0A8),
    draw: Color(0xFFA8B4A4),
    row: Color(0xFF131A1E),
    gold: Color(0xFFFFD23A),
    greenText: Color(0xFFA8E89C),
    link: Color(0xFF5CE0FF),
  ),
);

ThemeData _build({
  required Brightness brightness,
  required Color primary,
  required Color onPrimary,
  required Color scaffold,
  required Color surface,
  required Color header,
  required Color field,
  required Color onSurface,
  required Color onSurfaceVariant,
  required Color outline,
  required Color outlineVariant,
  required Color error,
  required LwColors lw,
}) {
  final scheme =
      ColorScheme.fromSeed(seedColor: primary, brightness: brightness).copyWith(
        primary: primary,
        onPrimary: onPrimary,
        surface: surface,
        onSurface: onSurface,
        onSurfaceVariant: onSurfaceVariant,
        surfaceContainerLowest: field,
        surfaceContainerLow: surface,
        surfaceContainer: surface,
        surfaceContainerHigh: header,
        surfaceContainerHighest: lw.row,
        outline: outline,
        outlineVariant: outlineVariant,
        error: error,
      );
  const square = RoundedRectangleBorder();
  final squareButton = ButtonStyle(
    shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: scaffold,
    extensions: [lw],
    appBarTheme: AppBarTheme(
      backgroundColor: header,
      foregroundColor: onSurface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      shape: Border(bottom: BorderSide(color: outlineVariant)),
      titleTextStyle: TextStyle(
        color: onSurface,
        fontSize: 20,
        fontWeight: FontWeight.bold,
      ),
    ),
    cardTheme: CardThemeData(
      color: surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: outline, width: 1.5),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(side: BorderSide(color: outline)),
      side: BorderSide(color: outline),
      backgroundColor: surface,
    ),
    dialogTheme: const DialogThemeData(shape: square),
    bottomSheetTheme: BottomSheetThemeData(
      shape: square,
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
    ),
    popupMenuTheme: const PopupMenuThemeData(shape: square),
    snackBarTheme: const SnackBarThemeData(shape: square),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: field,
      border: const OutlineInputBorder(borderRadius: BorderRadius.zero),
    ),
    filledButtonTheme: FilledButtonThemeData(style: squareButton),
    outlinedButtonTheme: OutlinedButtonThemeData(style: squareButton),
    textButtonTheme: TextButtonThemeData(style: squareButton),
    elevatedButtonTheme: ElevatedButtonThemeData(style: squareButton),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      shape: square,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: header,
      surfaceTintColor: Colors.transparent,
      indicatorShape: square,
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: header,
      indicatorShape: square,
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      shape: Border(),
      collapsedShape: Border(),
    ),
    dividerTheme: DividerThemeData(color: outlineVariant),
  );
}
