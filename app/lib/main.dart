import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import 'core/languages.dart';
import 'core/settings.dart';
import 'l10n/strings.dart';
import 'screens/home_screen.dart';
import 'screens/join_organization_screen.dart';
import 'screens/sign_in_screen.dart';
import 'screens/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(RemoteAssistApp(settings: await Settings.load()));
}

class RemoteAssistApp extends StatelessWidget {
  const RemoteAssistApp({super.key, required this.settings});

  final Settings settings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) => MaterialApp(
      onGenerateTitle: (context) => Strings.of(context).appTitle,
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(Brightness.dark),
      localizationsDelegates: Strings.localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      // 画面の文字も、選んだ言語に合わせる
      locale: screenLocale(settings.language, PlatformDispatcher.instance.locale),
      home: !settings.signedIn
          ? SignInScreen(settings: settings)
          : settings.needsOrganization
          ? JoinOrganizationScreen(settings: settings)
          : HomeScreen(settings: settings),
    ),
  );
}
