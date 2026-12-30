import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../call/caption.dart';
import '../core/api_client.dart';
import '../core/languages.dart';
import '../l10n/strings.dart';
import 'caption_panel.dart';

String reportHeading(Strings strings, ReportKind kind) => switch (kind) {
  ReportKind.done => strings.reportDone,
  ReportKind.finding => strings.reportFinding,
  ReportKind.instruction => strings.reportInstruction,
  ReportKind.remaining => strings.reportRemaining,
  ReportKind.caution => strings.reportCaution,
};

/// AIが字幕から作った、通話の要約と作業報告。項目を押すと、もとになった字幕を見られる。
class ReportCard extends StatelessWidget {
  const ReportCard({
    super.key,
    required this.report,
    required this.language,
    required this.title,
    required this.captions,
    required this.me,
    required this.names,
  });

  final CallReport report;

  /// 読む言語。まとめにない言語なら、最初の言語で出す。
  final String language;

  /// 写し取るときに付ける、日時と相手の名前。
  final String title;
  final List<Caption> captions;
  final String me;
  final Map<String, String> names;

  String get _shown =>
      report.summary.containsKey(language) ? language : report.summary.keys.firstOrNull ?? language;

  String _mark(Strings strings, String text, bool unproven) =>
      unproven ? '$text（${strings.reportCheckNumbers}）' : text;

  String _asText(Strings strings) => [
    title,
    '',
    strings.reportSummary,
    _mark(strings, report.summary[_shown] ?? '', report.summaryUnproven),
    for (final kind in ReportKind.values)
      if (report.items.where((i) => i.kind == kind).toList() case final items
          when items.isNotEmpty) ...[
        '',
        reportHeading(strings, kind),
        for (final item in items) '・${_mark(strings, item.texts[_shown] ?? '', item.unproven)}',
      ],
    '',
    strings.reportNote,
  ].join('\n');

  Future<void> _copy(BuildContext context) async {
    final strings = Strings.of(context), messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: _asText(strings)));
    messenger.showSnackBar(SnackBar(content: Text(strings.reportCopied)));
  }

  Future<void> _showSource(BuildContext context, ReportItem item) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Text(Strings.of(context).reportSource, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          for (final caption in captions.where((c) => item.captions.contains(c.id)))
            Align(
              alignment: caption.speaker == me
                  ? AlignmentDirectional.centerEnd
                  : AlignmentDirectional.centerStart,
              child: CaptionTile(
                caption: caption,
                mine: caption.speaker == me,
                speakerName: caption.speaker == me ? null : names[caption.speaker] ?? '',
              ),
            ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context), scheme = theme.colorScheme;
    if (report.state != ReportState.saved) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Text(
          report.state == ReportState.working ? strings.reportWorking : strings.reportFailed,
        ),
      );
    }
    final direction = languages[_shown]?.rtl ?? false ? TextDirection.rtl : TextDirection.ltr;
    Widget body(String text, bool unproven) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          text,
          textDirection: direction,
          style: theme.textTheme.bodyLarge?.copyWith(locale: textLocale(_shown)),
        ),
        if (unproven)
          Text(
            strings.reportCheckNumbers,
            style: theme.textTheme.labelMedium?.copyWith(color: scheme.error),
          ),
      ],
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(strings.reportSummary, style: theme.textTheme.titleMedium)),
                IconButton(
                  tooltip: strings.reportCopy,
                  icon: const Icon(Icons.copy),
                  onPressed: () => _copy(context),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: body(report.summary[_shown] ?? '', report.summaryUnproven),
            ),
            for (final kind in ReportKind.values)
              if (report.items.where((i) => i.kind == kind).toList() case final items
                  when items.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(reportHeading(strings, kind), style: theme.textTheme.titleSmall),
                for (final item in items)
                  InkWell(
                    onTap: () => _showSource(context, item),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(0, 8, 8, 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Expanded(child: body(item.texts[_shown] ?? '', item.unproven)),
                          Icon(Icons.chevron_right, size: 20, color: scheme.onSurfaceVariant),
                        ],
                      ),
                    ),
                  ),
              ],
            const SizedBox(height: 12),
            Text(
              strings.reportNote,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
