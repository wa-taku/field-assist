import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/settings.dart';
import '../devices/phone.dart';
import '../devices/phone_alerts.dart';
import '../devices/phone_voice.dart';
import '../l10n/strings.dart';
import 'ask_alone_screen.dart';
import 'broadcast_list_screen.dart';
import 'call_screen.dart';
import 'errors.dart';
import 'history_screen.dart';
import 'language_picker.dart';
import 'open_screen.dart';
import 'settings_screen.dart';
import 'theme.dart';

/// 配信するか、配信を見るか、1人でAIに聞くかを選ぶ。
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.settings});

  final Settings settings;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), scheme = Theme.of(context).colorScheme;
    void open(Widget screen) => openScreen(context, screen);
    final link = settings.link;
    // 圏外と出ていても、つながった直後かもしれない。押したときに確かめ直す
    Future<void> openOnline(Widget Function() screen) async {
      if (link.offline) await link.check();
      if (!link.offline && context.mounted) open(screen());
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(strings.appTitle),
        actions: [
          IconButton(
            tooltip: strings.history,
            icon: const Icon(Icons.history),
            onPressed: () => open(HistoryScreen(settings: settings)),
          ),
          IconButton(
            tooltip: strings.settings,
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => open(SettingsScreen(settings: settings)),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListenableBuilder(
              listenable: link,
              builder: (context, _) => LayoutBuilder(
                builder: (context, constraints) {
                  final choices = [
                    _Choice(
                      icon: Icons.videocam_rounded,
                      title: strings.startBroadcast,
                      hint: strings.startBroadcastHint,
                      background: liveColor,
                      foreground: Colors.white,
                      dim: link.offline,
                      onTap: () => openOnline(() => CallScreen.broadcast(settings: settings)),
                    ),
                    _Choice(
                      icon: Icons.live_tv_rounded,
                      title: strings.watch,
                      hint: strings.watchHint,
                      background: scheme.primary,
                      foreground: scheme.onPrimary,
                      dim: link.offline,
                      onTap: () => openOnline(() => BroadcastListScreen(settings: settings)),
                    ),
                  ];
                  // 横向きや小さい画面でも、どちらのボタンも必ず見える大きさにする
                  final wide = constraints.maxWidth > constraints.maxHeight;
                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 16,
                      children: [
                        if (settings.mustSignIn)
                          ClipRRect(
                            borderRadius: BorderRadius.circular(20),
                            child: ErrorBanner(
                              settings: settings,
                              error: const ApiException('sign_in_required'),
                            ),
                          ),
                        if (wide)
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 16,
                              children: [for (final c in choices) Expanded(child: c)],
                            ),
                          )
                        else
                          ...choices,
                        if (settings.canAskAlone)
                          _Choice(
                            icon: Icons.photo_camera_rounded,
                            title: strings.askAi,
                            hint: strings.askAloneHint,
                            background: scheme.secondaryContainer,
                            foreground: scheme.onSecondaryContainer,
                            small: true,
                            onTap: () => open(
                              // 外部機器に対応するときは、ここで使うカメラやマイクを選ぶ
                              AskAloneScreen(
                                settings: settings,
                                camera: PhonePhoto(),
                                voiceInput: PhoneVoiceInput(),
                                voiceOutput: PhoneVoiceOutput(),
                                alerts: PhoneAlerts(),
                              ),
                            ),
                          ),
                        const SizedBox(height: 8),
                        LanguagePicker(settings: settings),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.icon,
    required this.title,
    required this.hint,
    required this.background,
    required this.foreground,
    required this.onTap,
    this.small = false,
    this.dim = false,
  });

  final IconData icon;
  final String title;
  final String hint;
  final Color background;
  final Color foreground;
  final VoidCallback onTap;

  /// 絵と文字を横に並べて、低くする。
  final bool small;

  /// いまは使えないので、淡くする。
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(
          title,
          style: (small ? text.titleLarge : text.headlineMedium)?.copyWith(
            color: foreground,
            fontWeight: FontWeight.w700,
          ),
        ),
        Text(hint, style: (small ? text.bodyMedium : text.bodyLarge)?.copyWith(color: foreground)),
      ],
    );
    return Semantics(
      button: true,
      enabled: !dim,
      child: Material(
        color: dim ? background.withValues(alpha: 0.38) : background,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: small
              ? Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                  child: Row(
                    spacing: 20,
                    children: [
                      Icon(icon, size: 40, color: foreground),
                      Expanded(child: words),
                    ],
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 28,
                    children: [
                      Icon(icon, size: 48, color: foreground),
                      words,
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
