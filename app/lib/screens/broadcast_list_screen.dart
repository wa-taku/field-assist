import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/languages.dart';
import '../core/server_link.dart';
import '../core/settings.dart';
import '../l10n/strings.dart';
import 'call_screen.dart';
import 'errors.dart';
import 'link_frame.dart';
import 'open_screen.dart';
import 'theme.dart';

/// いま配信している人の一覧。
class BroadcastListScreen extends StatefulWidget {
  const BroadcastListScreen({super.key, required this.settings});

  final Settings settings;

  @override
  State<BroadcastListScreen> createState() => _BroadcastListScreenState();
}

class _BroadcastListScreenState extends State<BroadcastListScreen> with ReloadWhenOnline {
  static const _interval = Duration(seconds: 3);

  List<Broadcast>? _items;
  ApiException? _error;
  Timer? _timer;
  bool _inCall = false;

  @override
  ServerLink get link => widget.settings.link;

  @override
  void reload() {
    if (!_inCall) unawaited(_load());
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    _timer?.cancel();
    try {
      final items = await widget.settings.api.broadcasts();
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _error = error);
    }
    _timer?.cancel();
    if (!_inCall) _timer = Timer(_interval, _load);
  }

  Future<void> _open(Broadcast broadcast) async {
    if (_inCall) return; // 2つを同時に押したときは、先の1つだけに入る
    _inCall = true;
    _timer?.cancel();
    await openScreen(context, CallScreen.watch(settings: widget.settings, broadcast: broadcast));
    _inCall = false;
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), items = _items, error = _error;
    return Scaffold(
      appBar: AppBar(title: Text(strings.liveNow)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              children: [
                if (error != null) ErrorBanner(settings: widget.settings, error: error),
                Expanded(
                  child: items == null
                      ? Center(child: error == null ? const CircularProgressIndicator() : null)
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: items.isEmpty
                              ? _Empty(strings: strings)
                              : ListView.separated(
                                  padding: const EdgeInsets.all(16),
                                  itemCount: items.length,
                                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                                  itemBuilder: (_, i) => _Item(
                                    broadcast: items[i],
                                    language: widget.settings.language,
                                    offline: link.offline,
                                    onOpen: () => _open(items[i]),
                                  ),
                                ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.strings});

  final Strings strings;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(32, 96, 32, 32),
    children: [
      Text(
        strings.noBroadcasts,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 8),
      Text(strings.noBroadcastsHint, textAlign: TextAlign.center),
    ],
  );
}

class _Item extends StatelessWidget {
  const _Item({
    required this.broadcast,
    required this.language,
    required this.offline,
    required this.onOpen,
  });

  final Broadcast broadcast;

  /// 自分の話す言語。
  final String language;

  /// 圏外なので、いまは入れない。つながると、一覧も新しくなる。
  final bool offline;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context);
    // 翻訳が混み合っていても、同じ言語なら入れる
    final full = !broadcast.canTranslate && !sameSpeech(broadcast.language, language);
    final open = broadcast.available && !full;
    final minutes = DateTime.now().difference(broadcast.startedAt).inMinutes;
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        enabled: open && !offline,
        onTap: onOpen,
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        title: Text(
          broadcast.broadcasterName,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Text(
              '${languageName(broadcast.language)} · '
              '${strings.startedAgo(minutes < 0 ? 0 : minutes)}',
            ),
            // 入る前に、記録が残ることを知らせる
            if (broadcast.keepRecording || broadcast.keepCaptions)
              Text(
                [
                  if (broadcast.keepRecording) strings.willBeRecorded,
                  if (broadcast.keepCaptions) strings.captionsKept,
                ].join(' · '),
              ),
          ],
        ),
        trailing: Text(
          open
              ? strings.available
              : broadcast.available
              ? strings.translationFull
              : strings.busy,
          style: theme.textTheme.labelLarge?.copyWith(
            color: open && !offline ? liveColorOn(theme.brightness) : theme.disabledColor,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
