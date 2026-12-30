import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// 触っていなくても、画面が消えないようにする。
Future<void> keepScreenOn(bool on) async {
  try {
    await WakelockPlus.toggle(enable: on);
  } on Object catch (error) {
    // 省電力の設定などで断られても、ほかの動きには影響しない
    debugPrint('could not control the wake lock: $error');
  }
}
