import 'package:material_ui/material_ui.dart';

/// 配信中を示す色。ボタンと「配信中」の印だけに使う。
const liveColor = Color(0xFFC2410C);

/// 背景の上の文字に使うときの、配信中の色。
Color liveColorOn(Brightness brightness) =>
    brightness == Brightness.dark ? const Color(0xFFFFB08A) : liveColor;

ThemeData appTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF0B5C6B),
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
  );
  // 手袋をしたままでも押せるように、ボタンを大きくする
  const buttonSize = Size(64, 56);
  final buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: buttonSize,
        shape: buttonShape,
        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(minimumSize: buttonSize, shape: buttonShape),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}

/// 日本語と中国語は同じ文字でも字形が違うため、文の言語に合った字形で表示する。
Locale textLocale(String language) => language == 'zh'
    ? const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans')
    : Locale(language);
