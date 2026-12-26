import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../l10n/strings.dart';
import 'language_picker.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.settings});

  final Settings settings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) {
      final strings = Strings.of(context);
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
                  heading(strings.displaySection),
                  SwitchListTile(
                    title: Text(strings.showCompact),
                    subtitle: Text(strings.showCompactHint),
                    value: settings.showCompactPreview,
                    onChanged: settings.setShowCompactPreview,
                  ),
                  heading(strings.accountSection),
                  ListTile(title: Text(settings.name ?? ''), subtitle: Text(settings.apiUrl)),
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
