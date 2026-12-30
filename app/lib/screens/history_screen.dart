import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/server_link.dart';
import '../core/settings.dart';
import '../l10n/delegates.dart';
import '../l10n/strings.dart';
import 'errors.dart';
import 'history_detail_screen.dart';
import 'link_frame.dart';
import 'open_screen.dart';

String dateTimeLabel(BuildContext context, DateTime time) {
  return dateFormat(context).add_Hm().format(time.toLocal());
}

/// 自分以外の参加者の名前。
String peerNames(HistoryItem item, String me) =>
    item.people.where((p) => p.id != me).map((p) => p.name).join(' / ');

/// 録画か字幕が残っている通話の一覧。
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, required this.settings});

  final Settings settings;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> with ReloadWhenOnline {
  List<HistoryItem>? _items;
  ApiException? _error;

  @override
  ServerLink get link => widget.settings.link;

  @override
  void reload() {
    if (_error != null) _load();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await widget.settings.api.history();
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
      });
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _open(HistoryItem item) async {
    await openScreen(context, HistoryDetailScreen(settings: widget.settings, id: item.id));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context);
    final items = _items, error = _error;
    Widget message(String title, String body) => ListView(
      padding: const EdgeInsets.fromLTRB(32, 96, 32, 32),
      children: [
        Text(title, textAlign: TextAlign.center, style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(body, textAlign: TextAlign.center),
      ],
    );
    return Scaffold(
      appBar: AppBar(title: Text(strings.history)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: items == null && error == null
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _load,
                    child: error != null
                        ? ListView(
                            children: [ErrorBanner(settings: widget.settings, error: error)],
                          )
                        : items!.isEmpty
                        ? message(strings.noHistory, strings.noHistoryHint)
                        : ListView.separated(
                            itemCount: items.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (_, i) => _tile(items[i]),
                          ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _tile(HistoryItem item) {
    final strings = Strings.of(context);
    final minutes = item.endedAt.difference(item.startedAt).inMinutes;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      title: Text(peerNames(item, widget.settings.userId ?? '')),
      subtitle: Text(
        '${dateTimeLabel(context, item.startedAt)} · ${strings.minutesLong(minutes)}\n'
        '${[if (item.retention.recording) strings.recordingLabel, if (item.retention.captions) strings.captionsLabel].join(' · ')}',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _open(item),
    );
  }
}
