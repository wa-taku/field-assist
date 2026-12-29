import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../l10n/strings.dart';
import 'language_picker.dart';
import 'retention.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.settings});

  final Settings settings;

  Future<void> _changeServer(BuildContext context) async {
    final strings = Strings.of(context), navigator = Navigator.of(context);
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.changeServer),
        content: Text(strings.changeServerBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(strings.back)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(strings.signOut)),
        ],
      ),
    );
    if (agreed != true) return;
    navigator.popUntil((route) => route.isFirst);
    await settings.changeServer();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) {
      final strings = Strings.of(context), retention = settings.retention;
      final theme = Theme.of(context);
      Widget heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 28, 16, 4),
        child: Text(
          text,
          style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary),
        ),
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
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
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
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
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
                    subtitle: switch (settings.organization) {
                      null || '' => null,
                      final organization => Text(organization),
                    },
                  ),
                  ListTile(
                    leading: Icon(switch (settings.server) {
                      ServerPlace.cloud => Icons.cloud_outlined,
                      ServerPlace.local => Icons.computer_outlined,
                    }),
                    title: Text(switch (settings.server) {
                      ServerPlace.cloud => strings.connectedToCloud,
                      ServerPlace.local => strings.connectedToLocal,
                    }),
                    subtitle: Text(settings.apiUrl),
                    trailing: TextButton(
                      onPressed: () => _changeServer(context),
                      child: Text(strings.change),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.description_outlined),
                    title: Text(strings.licenses),
                    onTap: () =>
                        showLicensePage(context: context, applicationName: strings.appTitle),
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
