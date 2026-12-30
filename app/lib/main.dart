import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

import 'core/languages.dart';
import 'core/settings.dart';
import 'l10n/delegates.dart';
import 'l10n/strings.dart';
import 'screens/home_screen.dart';
import 'screens/join_organization_screen.dart';
import 'screens/link_frame.dart';
import 'screens/sign_in_screen.dart';
import 'screens/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kDebugMode) _showCallLog();
  final settings = await Settings.load(network: Connectivity().onConnectivityChanged);
  runApp(RemoteAssistApp(settings: settings));
}

/// 試験用のアプリだけ、LiveKitの部品の記録も出す。
///
/// 部品は、声や映像を送り直せなくても、アプリには知らせず、記録に残すだけのことがある。
void _showCallLog() {
  final steps = RegExp('publish|reconnect|restart|resum|negotiat|disconnect', caseSensitive: false);
  Logger.root.level = Level.FINE;
  Logger.root.onRecord.listen((record) {
    if (record.level < Level.INFO && !record.message.contains(steps)) return;
    final words = record.message.replaceAll(RegExp(r'\s+'), ' ');
    debugPrint('${record.loggerName}: ${words.length > 160 ? words.substring(0, 160) : words}');
  });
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
      localizationsDelegates: localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      // 画面の文字も、選んだ言語に合わせる
      locale: screenLocale(settings.language),
      builder: (context, child) => LinkFrame(link: settings.link, child: child!),
      home: !settings.signedIn
          ? SignInScreen(settings: settings)
          : settings.needsOrganization
          ? JoinOrganizationScreen(settings: settings)
          : HomeScreen(settings: settings),
    ),
  );
}
