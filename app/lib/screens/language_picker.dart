import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../l10n/strings.dart';
import 'theme.dart';

/// 自分が話す言語を選ぶ。言語名は、その言語自身の表記で出す。
class LanguagePicker extends StatelessWidget {
  const LanguagePicker({super.key, required this.settings});

  final Settings settings;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      Text(Strings.of(context).myLanguage, style: Theme.of(context).textTheme.labelLarge),
      SegmentedButton<String>(
        style: SegmentedButton.styleFrom(minimumSize: const Size(0, 52)),
        showSelectedIcon: false,
        segments: [
          for (final MapEntry(:key, :value) in languages.entries)
            ButtonSegment(
              value: key,
              label: Text(value, style: TextStyle(locale: textLocale(key))),
            ),
        ],
        selected: {settings.language},
        onSelectionChanged: (selected) => settings.setLanguage(selected.first),
      ),
    ],
  );
}
