import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:remote_assist/call/caption.dart';
import 'package:remote_assist/core/settings.dart';
import 'package:remote_assist/l10n/strings.dart';
import 'package:remote_assist/main.dart';
import 'package:remote_assist/screens/caption_panel.dart';
import 'package:remote_assist/screens/home_screen.dart';
import 'package:remote_assist/screens/settings_screen.dart';
import 'package:remote_assist/screens/sign_in_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<Settings> settings({bool signedIn = true, String language = 'ja'}) {
  SharedPreferences.setMockInitialValues({
    'language': language,
    if (signedIn) ...{'token': 't', 'user_id': 'me', 'name': '山田'},
  });
  SharedPreferences.resetStatic();
  return Settings.load();
}

Widget app(Widget home, {String language = 'ja', double textScale = 1}) => MaterialApp(
  locale: Locale(language),
  localizationsDelegates: Strings.localizationsDelegates,
  supportedLocales: Strings.supportedLocales,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
    child: child!,
  ),
  home: home,
);

void main() {
  testWidgets('ログインしていれば、配信と視聴を選べる', (tester) async {
    await tester.pumpWidget(RemoteAssistApp(settings: await settings()));
    await tester.pumpAndSettle();
    expect(find.text('配信する'), findsOneWidget);
    expect(find.text('配信を見る'), findsOneWidget);
    await tester.tap(find.text('中文'));
    await tester.pumpAndSettle();
    expect(find.text('观看直播'), findsOneWidget);
  });

  testWidgets('ログインには名前とアクセスコードが必要', (tester) async {
    await tester.pumpWidget(RemoteAssistApp(settings: await settings(signedIn: false)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'サインイン'));
    await tester.tap(find.widgetWithText(FilledButton, 'サインイン'));
    await tester.pump();
    expect(find.text('入力してください'), findsNWidgets(2));
  });

  // 狭い画面、横向き、大きな文字でも、はみ出さないことを確かめる
  for (final language in languages.keys) {
    for (final (size, scale) in [
      (const Size(320, 568), 1.0),
      (const Size(360, 740), 2.0),
      (const Size(740, 360), 1.3),
    ]) {
      testWidgets('はみ出さない $language ${size.width}x${size.height} 文字$scale倍', (tester) async {
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final s = await settings(language: language);
        const caption = Caption(
          id: '1',
          speaker: 'w',
          sourceLanguage: 'ja',
          language: 'en',
          source: '配電盤の遮断器を切ってから、冷却水ポンプの止め弁を閉めてください。',
          translation:
              'Turn off the circuit breaker in the distribution board, then close the stop valve.',
          translationFinal: true,
          terms: [Term('配電盤', 'distribution board'), Term('遮断器', 'circuit breaker')],
        );
        for (final screen in [
          HomeScreen(settings: s),
          SettingsScreen(settings: s),
          SignInScreen(settings: s),
          Scaffold(
            body: ListView(
              children: const [
                CaptionTile(caption: caption, mine: false),
                CaptionTile(caption: caption, mine: true),
              ],
            ),
          ),
        ]) {
          await tester.pumpWidget(app(screen, language: language, textScale: scale));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '${screen.runtimeType}');
        }
      });
    }
  }
}
