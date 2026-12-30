import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'devices.dart';
import 'phone_voice.dart';
import 'tones.dart';

/// 音と振動の合図。
///
/// 通話の音声やマイクを止めないように、OSの部品で直接鳴らす。
class PhoneAlerts implements Alerts {
  static const _channel = MethodChannel('remote_assist/alerts');
  static final _lost = tones([660, 440], milliseconds: 180, volume: 0.5, decay: 8);
  static final _back = tones([660, 880], milliseconds: 180, volume: 0.5, decay: 8);

  late final _output = PhoneVoiceOutput();

  @override
  void lost() => unawaited(_play(true));

  @override
  void back() => unawaited(_play(false));

  Future<void> _play(bool lost) async {
    final sound = lost ? _lost : _back;
    try {
      if (kIsWeb) {
        await _output.play(sound);
      } else {
        await _channel.invokeMethod<void>('play', {'lost': lost, 'sound': sound});
      }
    } on Object catch (error) {
      debugPrint('could not play the alert: $error'); // 画面でも知らせている
    }
  }
}
