import 'package:flutter/material.dart';

/// Leaf watercolor stops used by both the home vine and the section list vine.
class BotanicalLeafPalette {
  const BotanicalLeafPalette({
    required this.light,
    required this.mid,
    required this.dark,
    required this.sinusShadow,
    required this.edge,
  });

  final Color light;
  final Color mid;
  final Color dark;
  final Color sinusShadow;
  final Color edge;
}

/// Shared adaptive light (ivory) and dark (deep forest charcoal) palette for
/// Tenerumi's botanical home, section note list, and library surfaces.
class BotanicalPalette {
  const BotanicalPalette({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.surfaceRaised,
    required this.border,
    required this.divider,
    required this.ink,
    required this.inkMuted,
    required this.accent,
    required this.fabBackground,
    required this.fabForeground,
    required this.stemLight,
    required this.stemMid,
    required this.stemDark,
    required this.stemHighlight,
    required this.stemSheen,
    required this.tendrilStart,
    required this.tendrilEnd,
    required this.leafVein,
    required this.leafVeinHighlight,
    required this.leaves,
    required this.labelSurface,
    required this.labelText,
    required this.labelBorder,
    required this.labelShadow,
    required this.addFill,
    required this.addBorder,
    required this.addText,
    required this.leafSplash,
    required this.leafHighlight,
    required this.leafHover,
    required this.actionButtonBorder,
    required this.thumbnailPaper,
    required this.thumbnailBorder,
    required this.thumbnailLine,
    required this.chipSelectedBg,
  });

  final Brightness brightness;
  final Color background;
  final Color surface;
  final Color surfaceRaised;
  final Color border;
  final Color divider;
  final Color ink;
  final Color inkMuted;
  final Color accent;
  final Color fabBackground;
  final Color fabForeground;
  final Color stemLight;
  final Color stemMid;
  final Color stemDark;
  final Color stemHighlight;
  final Color stemSheen;
  final Color tendrilStart;
  final Color tendrilEnd;
  final Color leafVein;
  final Color leafVeinHighlight;
  final List<BotanicalLeafPalette> leaves;
  final Color labelSurface;
  final Color labelText;
  final Border labelBorder;
  final List<BoxShadow> labelShadow;
  final Color addFill;
  final Color addBorder;
  final Color addText;
  final Color leafSplash;
  final Color leafHighlight;
  final Color leafHover;
  final Color actionButtonBorder;
  final Color thumbnailPaper;
  final Color thumbnailBorder;
  final Color thumbnailLine;
  final Color chipSelectedBg;

  bool get isDark => brightness == Brightness.dark;

  BotanicalLeafPalette leafVariant(int index) => leaves[index % leaves.length];

  static const BotanicalPalette light = BotanicalPalette(
    brightness: Brightness.light,
    background: Color(0xFFFCFDF7),
    surface: Color(0xFFF4F5EC),
    surfaceRaised: Color(0xFFFFFFFF),
    border: Color(0xFFDDDCD0),
    divider: Color(0xFFE6E4DA),
    ink: Color(0xFF18281B),
    inkMuted: Color(0xFF566057),
    accent: Color(0xFF21583B),
    fabBackground: Color(0xFF1F3B26),
    fabForeground: Color(0xFFFFFFFF),
    stemLight: Color(0xFF91C092),
    stemMid: Color(0xFF74A977),
    stemDark: Color(0xFF5A8D5E),
    stemHighlight: Color(0xFF9CCB9C),
    stemSheen: Color(0x66EEF5E7),
    tendrilStart: Color(0xFF6FA372),
    tendrilEnd: Color(0x6674A977),
    leafVein: Color(0xFFF6F5E8),
    leafVeinHighlight: Color(0x28FBFBF0),
    leaves: <BotanicalLeafPalette>[
      BotanicalLeafPalette(
        light: Color(0xFFBBE0B3),
        mid: Color(0xFFA2CD9D),
        dark: Color(0xFF88BA8B),
        sinusShadow: Color(0x2A5D8F61),
        edge: Color(0x426A9D6E),
      ),
      BotanicalLeafPalette(
        light: Color(0xFFB4D8AD),
        mid: Color(0xFF9AC697),
        dark: Color(0xFF7FB386),
        sinusShadow: Color(0x2A56875B),
        edge: Color(0x42629668),
      ),
      BotanicalLeafPalette(
        light: Color(0xFFB9DCAC),
        mid: Color(0xFFA0CB9A),
        dark: Color(0xFF86B888),
        sinusShadow: Color(0x2A5C8E60),
        edge: Color(0x42689B6C),
      ),
      BotanicalLeafPalette(
        light: Color(0xFFB2D6A8),
        mid: Color(0xFF99C595),
        dark: Color(0xFF82B685),
        sinusShadow: Color(0x2A598B5D),
        edge: Color(0x42659869),
      ),
      BotanicalLeafPalette(
        light: Color(0xFFBCE0B4),
        mid: Color(0xFFA3CE9E),
        dark: Color(0xFF8ABB8D),
        sinusShadow: Color(0x2A5F9163),
        edge: Color(0x426C9F70),
      ),
    ],
    labelSurface: Color(0x80C3E5B9),
    labelText: Color(0xFF1E3A26),
    labelBorder: Border.fromBorderSide(
      BorderSide(color: Color(0x38D2EFC9), width: 0.7),
    ),
    labelShadow: <BoxShadow>[
      BoxShadow(
        color: Color(0x0C24402B),
        blurRadius: 3.0,
        offset: Offset(0.0, 1.0),
      ),
    ],
    addFill: Color(0xECFBF9F1),
    addBorder: Color(0xFF8FB08D),
    addText: Color(0xFF284631),
    leafSplash: Color(0x36FFFFFF),
    leafHighlight: Color(0x1EFFFFFF),
    leafHover: Color(0x14FBF9F1),
    actionButtonBorder: Color(0xFFC8CCC0),
    thumbnailPaper: Color(0xFFFFFFFF),
    thumbnailBorder: Color(0xFFD2D5CA),
    thumbnailLine: Color(0xFFB0B7AC),
    chipSelectedBg: Color(0xFFE3ECE2),
  );

  static const BotanicalPalette dark = BotanicalPalette(
    brightness: Brightness.dark,
    background: Color(0xFF0F1410),
    surface: Color(0xFF171F19),
    surfaceRaised: Color(0xFF1F2921),
    border: Color(0xFF2E3A30),
    divider: Color(0xFF263028),
    ink: Color(0xFFEDF2EC),
    inkMuted: Color(0xFFA2AEA4),
    accent: Color(0xFF7EC489),
    fabBackground: Color(0xFF2F6B3F),
    fabForeground: Color(0xFFF4F9F3),
    stemLight: Color(0xFF79AD7B),
    stemMid: Color(0xFF56875A),
    stemDark: Color(0xFF365A39),
    stemHighlight: Color(0xFF89BA8B),
    stemSheen: Color(0x4CBCE4BD),
    tendrilStart: Color(0xFF699B6B),
    tendrilEnd: Color(0x554E7D52),
    leafVein: Color(0xFFBFD9C1),
    leafVeinHighlight: Color(0x1CD8EED9),
    leaves: <BotanicalLeafPalette>[
      BotanicalLeafPalette(
        light: Color(0xFF56885B),
        mid: Color(0xFF416B46),
        dark: Color(0xFF2E5033),
        sinusShadow: Color(0x40122215),
        edge: Color(0x6688B98B),
      ),
      BotanicalLeafPalette(
        light: Color(0xFF4F7F55),
        mid: Color(0xFF3B6441),
        dark: Color(0xFF294A2F),
        sinusShadow: Color(0x40101F13),
        edge: Color(0x667DAE81),
      ),
      BotanicalLeafPalette(
        light: Color(0xFF588A59),
        mid: Color(0xFF436E45),
        dark: Color(0xFF305232),
        sinusShadow: Color(0x40132415),
        edge: Color(0x6688BB89),
      ),
      BotanicalLeafPalette(
        light: Color(0xFF4D7B52),
        mid: Color(0xFF3A623F),
        dark: Color(0xFF28482D),
        sinusShadow: Color(0x40101E12),
        edge: Color(0x6679AA7D),
      ),
      BotanicalLeafPalette(
        light: Color(0xFF5B8C5E),
        mid: Color(0xFF457049),
        dark: Color(0xFF325435),
        sinusShadow: Color(0x40132516),
        edge: Color(0x668CBD8F),
      ),
    ],
    labelSurface: Color(0xC21B2D1F),
    labelText: Color(0xFFEAF4EA),
    labelBorder: Border.fromBorderSide(
      BorderSide(color: Color(0x558FBD92), width: 0.7),
    ),
    labelShadow: <BoxShadow>[
      BoxShadow(
        color: Color(0x28050A06),
        blurRadius: 3.0,
        offset: Offset(0.0, 1.0),
      ),
    ],
    addFill: Color(0xEB1A241C),
    addBorder: Color(0xFF66916A),
    addText: Color(0xFFDDEBE0),
    leafSplash: Color(0x28A8D8AA),
    leafHighlight: Color(0x18A8D8AA),
    leafHover: Color(0x14D8EED9),
    actionButtonBorder: Color(0xFF3A493D),
    thumbnailPaper: Color(0xFF1B241D),
    thumbnailBorder: Color(0xFF38463B),
    thumbnailLine: Color(0xFF6F7F72),
    chipSelectedBg: Color(0xFF243326),
  );

  static BotanicalPalette forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  static BotanicalPalette of(BuildContext context) =>
      forBrightness(Theme.of(context).brightness);

  static ThemeData? _lightThemeCache;
  static ThemeData? _darkThemeCache;
  static ThemeData? _darkPureBlackThemeCache;

  ThemeData toThemeData({bool pureBlack = false}) {
    if (identical(this, light) && !pureBlack) {
      return _lightThemeCache ??= _buildThemeData(pureBlack: false);
    }
    if (identical(this, dark)) {
      if (pureBlack) {
        return _darkPureBlackThemeCache ??= _buildThemeData(pureBlack: true);
      }
      return _darkThemeCache ??= _buildThemeData(pureBlack: false);
    }
    return _buildThemeData(pureBlack: pureBlack);
  }

  ThemeData _buildThemeData({required bool pureBlack}) {
    final base = isDark
        ? ThemeData.dark(useMaterial3: true)
        : ThemeData.light(useMaterial3: true);
    final colorScheme =
        ColorScheme.fromSeed(
          seedColor: isDark ? fabBackground : accent,
          brightness: brightness,
        ).copyWith(
          primary: accent,
          onPrimary: isDark ? const Color(0xFF0E1D11) : Colors.white,
          surface: background,
          surfaceContainerLowest: background,
          surfaceContainerLow: surface,
          surfaceContainer: surface,
          surfaceContainerHigh: surfaceRaised,
          surfaceContainerHighest: surfaceRaised,
          onSurface: ink,
          onSurfaceVariant: inkMuted,
          outline: actionButtonBorder,
          outlineVariant: border,
          primaryContainer: chipSelectedBg,
          onPrimaryContainer: ink,
        );

    return base.copyWith(
      colorScheme: colorScheme,
      scaffoldBackgroundColor: (isDark && pureBlack)
          ? Colors.black
          : background,
      textTheme: base.textTheme.apply(
        fontFamily: 'Inter',
        bodyColor: ink,
        displayColor: ink,
      ),
      primaryTextTheme: base.primaryTextTheme.apply(
        fontFamily: 'Inter',
        bodyColor: ink,
        displayColor: ink,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: const Border(),
      ),
      dividerTheme: DividerThemeData(color: divider, thickness: 1, space: 1),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: border),
        ),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: border),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surfaceRaised,
        elevation: isDark ? 0 : 3,
        shadowColor: const Color(0x1818281B),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: border),
        ),
        textStyle: TextStyle(fontFamily: 'Inter', color: ink),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          side: BorderSide(color: border),
        ),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: accent,
        unselectedLabelColor: inkMuted,
        indicatorColor: accent,
        dividerColor: divider,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: chipSelectedBg,
        side: BorderSide(color: border),
        shape: const StadiumBorder(),
        labelStyle: TextStyle(fontFamily: 'Inter', color: ink),
        secondaryLabelStyle: TextStyle(
          fontFamily: 'Inter',
          color: accent,
          fontWeight: FontWeight.w600,
        ),
        checkmarkColor: accent,
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        inactiveTrackColor: border,
        thumbColor: accent,
        overlayColor: accent.withValues(alpha: 0.14),
        valueIndicatorColor: accent,
        valueIndicatorTextStyle: TextStyle(
          fontFamily: 'Inter',
          color: isDark ? const Color(0xFF0E1D11) : Colors.white,
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return isDark ? const Color(0xFF0E1D11) : Colors.white;
          }
          return inkMuted;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return accent;
          return surfaceRaised;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return accent;
          return actionButtonBorder;
        }),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return accent;
          return inkMuted;
        }),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return chipSelectedBg;
            return surfaceRaised;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return accent;
            return ink;
          }),
          side: WidgetStateProperty.all(BorderSide(color: border)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isDark ? surfaceRaised : ink,
        contentTextStyle: TextStyle(
          fontFamily: 'Inter',
          color: isDark ? ink : surfaceRaised,
        ),
      ),
      bannerTheme: MaterialBannerThemeData(
        backgroundColor: surface,
        contentTextStyle: TextStyle(fontFamily: 'Inter', color: ink),
        dividerColor: divider,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceRaised,
        labelStyle: TextStyle(color: accent),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: accent, width: 1.5),
        ),
      ),
    );
  }
}
