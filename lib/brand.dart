import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'native.dart';

/// CallerReveal colors (from the logo) for the dark and the light look.
class Brand {
  const Brand._({
    required this.bg,
    required this.bar,
    required this.surface,
    required this.surface2,
    required this.border,
    required this.text,
    required this.muted,
    required this.accent,
    required this.onAccent,
    required this.green,
    required this.greenSoft,
    required this.onGreenSoft,
    required this.red,
    required this.redSoft,
    required this.amber,
    required this.blueSoft,
  });

  final Color bg, bar, surface, surface2, border, text, muted;
  final Color accent, onAccent, green, greenSoft, onGreenSoft, red, redSoft, amber, blueSoft;

  static const dark = Brand._(
    bg: Color(0xFF081428),
    bar: Color(0xFF0B1B36),
    surface: Color(0xFF0F2140),
    surface2: Color(0xFF0B1B36),
    border: Color(0xFF1E3D6B),
    text: Color(0xFFEAF2FF),
    muted: Color(0xFF8FA6C8),
    accent: Color(0xFF2EC5FF),
    onAccent: Color(0xFF062038),
    green: Color(0xFF35D07F),
    greenSoft: Color(0xFF12402E),
    onGreenSoft: Color(0xFFBDF5D5),
    red: Color(0xFFFF6B7A),
    redSoft: Color(0xFF3A1420),
    amber: Color(0xFFFFB547),
    blueSoft: Color(0xFF102F4F),
  );

  static const light = Brand._(
    bg: Color(0xFFF3F7FC),
    bar: Color(0xFFFFFFFF),
    surface: Color(0xFFFFFFFF),
    surface2: Color(0xFFEAF1FA),
    border: Color(0xFFD5E1F0),
    text: Color(0xFF0B1B36),
    muted: Color(0xFF52657F),
    accent: Color(0xFF0A7FBF),
    onAccent: Color(0xFFFFFFFF),
    green: Color(0xFF15803D),
    greenSoft: Color(0xFFDDF5E7),
    onGreenSoft: Color(0xFF0E5A2B),
    red: Color(0xFFC62839),
    redSoft: Color(0xFFFDE4E7),
    amber: Color(0xFFB45309),
    blueSoft: Color(0xFFDDEEFB),
  );

  static Brand of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  ThemeData theme(Brightness brightness) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: accent,
      onPrimary: onAccent,
      primaryContainer: blueSoft,
      onPrimaryContainer: text,
      secondary: green,
      onSecondary: brightness == Brightness.dark ? const Color(0xFF062A18) : Colors.white,
      secondaryContainer: greenSoft,
      onSecondaryContainer: onGreenSoft,
      tertiary: amber,
      onTertiary: Colors.black,
      error: red,
      onError: Colors.white,
      errorContainer: redSoft,
      onErrorContainer: text,
      surface: bg,
      onSurface: text,
      onSurfaceVariant: muted,
      surfaceContainerLowest: bg,
      surfaceContainerLow: surface,
      surfaceContainer: surface,
      surfaceContainerHigh: surface,
      surfaceContainerHighest: surface2,
      outline: border,
      outlineVariant: border,
    );
    final rounded = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: 'Cairo',
      scaffoldBackgroundColor: bg,
      appBarTheme: AppBarTheme(
        backgroundColor: bar,
        foregroundColor: text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(fontFamily: 'Cairo', fontSize: 20, fontWeight: FontWeight.w800, color: text),
        shape: Border(bottom: BorderSide(color: border)),
      ),
      cardTheme: CardThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: border),
        ),
      ),
      listTileTheme: ListTileThemeData(iconColor: accent, subtitleTextStyle: TextStyle(color: muted, fontFamily: 'Cairo', fontSize: 13)),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: onAccent,
          minimumSize: const Size(44, 48),
          shape: rounded,
          textStyle: const TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.w800, fontSize: 15),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: text,
          minimumSize: const Size(44, 48),
          side: BorderSide(color: border),
          shape: rounded,
          textStyle: const TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.w700),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: accent,
          textStyle: const TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.w700),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: border)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: accent, width: 2)),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface2,
        side: BorderSide(color: border),
        labelStyle: TextStyle(color: text, fontFamily: 'Cairo'),
      ),
      dividerTheme: DividerThemeData(color: border),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: bar,
        indicatorColor: blueSoft,
        surfaceTintColor: Colors.transparent,
        labelTextStyle: WidgetStatePropertyAll(TextStyle(fontFamily: 'Cairo', fontSize: 12, color: text)),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: brightness == Brightness.dark ? const Color(0xFF1B3358) : const Color(0xFF0B1B36),
        contentTextStyle: const TextStyle(fontFamily: 'Cairo', color: Colors.white),
        behavior: SnackBarBehavior.floating,
      ),
      dialogTheme: DialogThemeData(backgroundColor: surface, surfaceTintColor: Colors.transparent),
      bottomSheetTheme: BottomSheetThemeData(backgroundColor: surface, surfaceTintColor: Colors.transparent),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? onAccent : muted),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? accent : surface2),
      ),
    );
  }
}

/// Dark or light: the user's choice on this phone, else the server's `app_theme` setting
/// (dark | light | system), remembered for the next start.
class AppTheme {
  AppTheme._();

  /// 'server' (follow the setting), 'dark', 'light' or 'system'.
  static final choice = ValueNotifier<String>('server');
  static final _server = ValueNotifier<String>('dark');
  static final mode = ValueNotifier<ThemeMode>(ThemeMode.dark);

  static ThemeMode _toMode(String v) => switch (v) {
        'light' => ThemeMode.light,
        'system' => ThemeMode.system,
        _ => ThemeMode.dark,
      };

  static void _apply() {
    mode.value = _toMode(choice.value == 'server' ? _server.value : choice.value);
  }

  static Future<void> load() async {
    try {
      choice.value = await NativeCallerId.getText('theme') ?? 'server';
      _server.value = await NativeCallerId.getText('theme_server') ?? 'dark';
    } catch (e) {
      debugPrint('theme load $e');
    }
    _apply();
  }

  /// Called with the server's `app_theme` (from `me` or `app_info`).
  static void setServer(Object? value) {
    final v = '$value';
    if (!{'dark', 'light', 'system'}.contains(v) || v == _server.value) return;
    _server.value = v;
    NativeCallerId.setText('theme_server', v);
    _apply();
  }

  static Future<void> choose(String v) async {
    choice.value = v;
    await NativeCallerId.setText('theme', v);
    _apply();
  }
}
