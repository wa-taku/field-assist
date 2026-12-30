import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/settings.dart';
import '../l10n/strings.dart';

/// AIの答えを読み上げるかを切り替える。[onOff] で、いま鳴っている声を止める。
class ReadAloudButton extends StatelessWidget {
  const ReadAloudButton({super.key, required this.settings, required this.onOff});

  final Settings settings;
  final VoidCallback? onOff;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) {
      final strings = Strings.of(context), on = settings.readAloud;
      return IconButton(
        tooltip: on ? strings.readAloudOff : strings.readAloudOn,
        onPressed: () {
          if (on) onOff?.call();
          unawaited(settings.setReadAloud(!on));
        },
        icon: Icon(on ? Icons.volume_up : Icons.volume_off),
      );
    },
  );
}
