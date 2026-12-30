import 'package:material_ui/material_ui.dart';

import '../call/caption.dart';
import '../core/api_client.dart';
import '../core/server_link.dart';
import '../core/settings.dart';
import '../l10n/delegates.dart';
import '../l10n/strings.dart';
import 'caption_panel.dart';
import 'errors.dart';
import 'history_screen.dart';
import 'link_frame.dart';
import 'recording_player.dart';
import 'report_card.dart';
import 'retention.dart';

/// 1回の通話の録画、要約と作業報告、字幕。配信者は、保存期間の変更と削除ができる。
class HistoryDetailScreen extends StatefulWidget {
  const HistoryDetailScreen({super.key, required this.settings, required this.id});

  final Settings settings;
  final String id;

  @override
  State<HistoryDetailScreen> createState() => _HistoryDetailScreenState();
}

class _HistoryDetailScreenState extends State<HistoryDetailScreen> with ReloadWhenOnline {
  late final ApiClient _api = widget.settings.api;
  HistoryDetail? _detail;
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
      final detail = await _api.historyDetail(widget.id);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _error = null;
      });
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<bool> _confirm(String title, String body) async {
    final strings = Strings.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(strings.cancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.delete),
          ),
        ],
      ),
    );
    return yes ?? false;
  }

  /// 失敗したら知らせて、画面はそのままにする。
  Future<bool> _try(Future<void> Function() work) async {
    try {
      await work();
      return true;
    } on ApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errorMessage(Strings.of(context), error))));
      }
      return false;
    }
  }

  Future<void> _changePeriod(
    HistoryItem item,
    int? days,
    Future<void> Function(String id, int? days) change,
  ) async {
    final strings = Strings.of(context);
    final expired = days != null && item.endedAt.add(Duration(days: days)).isBefore(DateTime.now());
    if (expired && !await _confirm(strings.expireNowTitle, strings.expireNowBody)) return;
    if (await _try(() => change(item.id, days)) && mounted) await _load();
  }

  Future<void> _delete(HistoryItem item) async {
    final strings = Strings.of(context);
    if (!await _confirm(strings.deleteHistoryTitle, strings.deleteHistoryBody)) return;
    if (await _try(() => _api.deleteHistory(item.id)) && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final detail = _detail, error = _error;
    return Scaffold(
      appBar: AppBar(
        // 日時は、狭い画面でも省かずに出す
        title: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            detail == null ? strings.history : dateTimeLabel(context, detail.item.startedAt),
          ),
        ),
        actions: [
          if (detail != null && detail.item.mine)
            IconButton(
              tooltip: strings.deleteHistory,
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _delete(detail.item),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: error != null
              ? ErrorBanner(settings: widget.settings, error: error)
              : detail == null
              ? const CircularProgressIndicator()
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: _content(detail),
                ),
        ),
      ),
    );
  }

  Widget _content(HistoryDetail detail) {
    final strings = Strings.of(context), item = detail.item, me = widget.settings.userId ?? '';
    final myLanguage =
        item.people.where((p) => p.id == me).firstOrNull?.language ?? widget.settings.language;
    final log = CaptionLog(me: me, language: myLanguage, limit: detail.captions.length + 1);
    detail.captions.forEach(log.add);
    final names = {for (final p in item.people) p.id: p.name};
    final playable = detail.recordings.any((r) => r.url != null);
    return CustomScrollView(
      slivers: [
        SliverList.list(
          children: [
            for (final recording in detail.recordings)
              switch (recording.state) {
                // 録画を使わない設定に変えたサーバーは、保存済みの録画のURLも返さない
                RecordingState.saved when recording.url == null => _note(strings.playbackFailed),
                RecordingState.saved => RecordingPlayer(
                  // 保存期間を変えて読み直しても、再生を続ける
                  key: ValueKey(recording.startedAt),
                  url: recording.url!,
                ),
                RecordingState.processing => _note(strings.recordingProcessing),
                RecordingState.failed => _note(strings.recordingLost),
              },
            if (playable) _note(strings.recordingSides),
            if (detail.report case final report?)
              ReportCard(
                report: report,
                language: myLanguage,
                title:
                    '${dateTimeLabel(context, item.startedAt)}  ${item.people.map((p) => p.name).join(' / ')}',
                captions: log.items,
                me: me,
                names: names,
              ),
            if (item.retention.recording)
              _period(
                item,
                strings.recordingPeriod,
                item.retention.recordingDays,
                _api.setRecordingDays,
              ),
            if (item.retention.captions)
              _period(
                item,
                strings.captionsPeriod,
                item.retention.captionsDays,
                _api.setCaptionsDays,
              ),
            const Divider(),
          ],
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          sliver: SliverList.builder(
            itemCount: log.items.length,
            itemBuilder: (_, i) {
              final caption = log.items[i], mine = caption.speaker == me;
              return Align(
                alignment: mine ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
                child: CaptionTile(
                  caption: caption,
                  mine: mine,
                  speakerName: mine ? null : names[caption.speaker],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _note(String text) =>
      Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Text(text));

  Widget _period(
    HistoryItem item,
    String title,
    int? days,
    Future<void> Function(String id, int? days) change,
  ) => PeriodTile(
    title: title,
    days: days,
    note: days == null
        ? null
        : Strings.of(
            context,
          ).deletedOn(dateFormat(context).format(item.endedAt.add(Duration(days: days)).toLocal())),
    onChanged: item.mine ? (picked) => _changePeriod(item, picked, change) : null,
  );
}
