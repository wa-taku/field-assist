import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../l10n/strings.dart';
import 'language_picker.dart';
import 'retention.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.settings});

  final Settings settings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) {
      final strings = Strings.of(context), retention = settings.retention;
      Widget heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 28, 20, 4),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall),
      );
      return Scaffold(
        appBar: AppBar(title: Text(strings.settings)),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    child: LanguagePicker(settings: settings),
                  ),
                  heading(strings.audioSection),
                  SwitchListTile(
                    title: Text(strings.pushToTalk),
                    subtitle: Text(strings.pushToTalkHint),
                    value: settings.pushToTalk,
                    onChanged: settings.setPushToTalk,
                  ),
                  SwitchListTile(
                    title: Text(strings.holdMic),
                    subtitle: Text(strings.holdMicHint),
                    value: settings.holdMicWhilePlaying,
                    // 「押して話す」では押したときだけ話すので、この設定は使わない
                    onChanged: settings.pushToTalk ? null : settings.setHoldMicWhilePlaying,
                  ),
                  heading(strings.recordSection),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                    child: Text(strings.recordSectionHint),
                  ),
                  SwitchListTile(
                    title: Text(strings.keepRecording),
                    subtitle: Text(
                      settings.recordingAvailable
                          ? strings.keepRecordingHint
                          : strings.recordingUnavailable,
                    ),
                    value: retention.recording,
                    onChanged: settings.recordingAvailable ? settings.setKeepRecording : null,
                  ),
                  if (retention.recording)
                    PeriodTile(
                      title: strings.recordingPeriod,
                      days: retention.recordingDays,
                      onChanged: settings.setRecordingDays,
                    ),
                  SwitchListTile(
                    title: Text(strings.keepCaptions),
                    subtitle: Text(strings.keepCaptionsHint),
                    value: retention.captions,
                    onChanged: settings.setKeepCaptions,
                  ),
                  if (retention.captions)
                    PeriodTile(
                      title: strings.captionsPeriod,
                      days: retention.captionsDays,
                      onChanged: settings.setCaptionsDays,
                    ),
                  heading(strings.displaySection),
                  SwitchListTile(
                    title: Text(strings.showCompact),
                    subtitle: Text(strings.showCompactHint),
                    value: settings.showCompactPreview,
                    onChanged: settings.setShowCompactPreview,
                  ),
                  heading(strings.accountSection),
                  ListTile(
                    title: Text(settings.name ?? ''),
                    subtitle: Text(
                      [
                        settings.organization,
                        settings.apiUrl,
                      ].nonNulls.where((text) => text.isNotEmpty).join('\n'),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.description_outlined),
                    title: Text(strings.licenses),
                    onTap: () => showLicensePage(
                      context: context,
                      applicationName: strings.appTitle,
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.logout),
                    title: Text(strings.signOut),
                    onTap: () {
                      Navigator.of(context).popUntil((route) => route.isFirst);
                      settings.signOut();
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
