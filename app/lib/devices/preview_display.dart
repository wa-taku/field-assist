import 'package:flutter/foundation.dart';

import 'devices.dart';

/// 外部の小型ディスプレイの代わりに、送る内容を画面で確認するための表示先。
class PreviewDisplay extends ValueNotifier<List<String>> implements CaptionDisplay {
  PreviewDisplay() : super(const []);

  @override
  final capabilities = const DisplayCapabilities(
    languages: {'ja', 'en', 'zh'},
    columns: 32,
    lines: 3,
  );

  @override
  Future<void> show(List<String> lines) async => value = lines;
}
