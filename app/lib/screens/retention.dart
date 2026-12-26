import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/settings.dart';
import '../l10n/strings.dart';

String periodLabel(Strings strings, int? days) => switch (days) {
  null => strings.keepForever,
  _ when days % 365 == 0 => strings.yearsCount(days ~/ 365),
  _ => strings.daysCount(days),
};

/// 保存期間を選ぶ。やめたときはnull、選んだときは日数の入った組を返す。
Future<({int? days})?> pickPeriod(BuildContext context, String title, int? current) =>
    showDialog<({int? days})>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          RadioGroup<int?>(
            groupValue: current,
            onChanged: (days) => Navigator.pop(context, (days: days)),
            child: Column(
              children: [
                for (final days in retentionDays)
                  RadioListTile<int?>(
                    value: days,
                    title: Text(periodLabel(Strings.of(context), days)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );

class PeriodTile extends StatelessWidget {
  const PeriodTile({
    super.key,
    required this.title,
    required this.days,
    required this.onChanged,
    this.note,
  });

  final String title;
  final int? days;
  final String? note;

  /// nullなら変えられない。
  final ValueChanged<int?>? onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(title),
    subtitle: Text([periodLabel(Strings.of(context), days), ?note].join('\n')),
    trailing: onChanged == null ? null : const Icon(Icons.expand_more),
    onTap: onChanged == null
        ? null
        : () async {
            final picked = await pickPeriod(context, title, days);
            if (picked != null && picked.days != days) onChanged!(picked.days);
          },
  );
}

/// 配信を始める前に、この配信で残すものを選ぶ。
class RetentionChips extends StatelessWidget {
  const RetentionChips({
    super.key,
    required this.retention,
    required this.recordingAvailable,
    required this.onChanged,
  });

  final Retention retention;
  final bool recordingAvailable;
  final ValueChanged<Retention> onChanged;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    // オンのときだけ、いつまで残るかを添える
    String label(String name, bool on, int? days) =>
        on ? '$name  ${periodLabel(strings, days)}' : name;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Text(strings.keepThisTime, style: Theme.of(context).textTheme.labelLarge),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (recordingAvailable)
              FilterChip(
                label: Text(
                  label(strings.recordingLabel, retention.recording, retention.recordingDays),
                ),
                selected: retention.recording,
                onSelected: (on) => onChanged(retention.copyWith(recording: on)),
              ),
            FilterChip(
              label: Text(label(strings.captionsLabel, retention.captions, retention.captionsDays)),
              selected: retention.captions,
              onSelected: (on) => onChanged(retention.copyWith(captions: on)),
            ),
          ],
        ),
      ],
    );
  }
}
