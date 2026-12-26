import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../l10n/strings.dart';
import 'broadcast_list_screen.dart';
import 'call_screen.dart';
import 'history_screen.dart';
import 'language_picker.dart';
import 'settings_screen.dart';
import 'theme.dart';

/// 配信するか、配信を見るかを選ぶ。
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.settings});

  final Settings settings;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), scheme = Theme.of(context).colorScheme;
    void open(Widget screen) =>
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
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
            child: LayoutBuilder(
              builder: (context, constraints) {
                final choices = [
                  _Choice(
                    icon: Icons.videocam_rounded,
                    title: strings.startBroadcast,
                    hint: strings.startBroadcastHint,
                    background: liveColor,
                    foreground: Colors.white,
                    onTap: () => open(CallScreen.broadcast(settings: settings)),
                  ),
                  _Choice(
                    icon: Icons.live_tv_rounded,
                    title: strings.watch,
                    hint: strings.watchHint,
                    background: scheme.primary,
                    foreground: scheme.onPrimary,
                    onTap: () => open(BroadcastListScreen(settings: settings)),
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
  });

  final IconData icon;
  final String title;
  final String hint;
  final Color background;
  final Color foreground;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 48, color: foreground),
                const SizedBox(height: 28),
                Text(
                  title,
                  style: text.headlineMedium?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(hint, style: text.bodyLarge?.copyWith(color: foreground)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
