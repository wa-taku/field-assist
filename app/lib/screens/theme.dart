import 'package:material_ui/material_ui.dart';

/// 配信中を示す色。ボタンと「配信中」の印だけに使う。
const liveColor = Color(0xFFC2410C);

/// 背景の上の文字に使うときの、配信中の色。
Color liveColorOn(Brightness brightness) =>
    brightness == Brightness.dark ? const Color(0xFFFFB08A) : liveColor;

ThemeData appTheme(Brightness brightness) {
  final colors = ColorScheme.fromSeed(
    seedColor: const Color(0xFF0B5C6B),
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
  );
  // 選んだ項目の文字は、そのままだと薄く、屋外で読みにくい
  final scheme = colors.copyWith(
    onSecondaryContainer: brightness == Brightness.dark
        ? const Color(0xFFDCEFF6)
        : const Color(0xFF1F363C),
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
    // 初めの設定では、0.5秒より長く押すと説明が出るだけで、押したことにならない
    tooltipTheme: const TooltipThemeData(triggerMode: TooltipTriggerMode.manual),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}
