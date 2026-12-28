import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// アプリが見えない間（画面を消した、ほかのアプリを開いた）も通話を続けるための、端末ごとの仕組み。
class BackgroundCall {
  static const _channel = MethodChannel('remote_assist/call');

  bool _on = false;
  bool _started = false;

  static bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// アプリが見えなくなると、カメラの映像が止まるか。
  ///
  /// iPhoneは、音声は続けられるが、カメラは必ず止まる。
  bool get stopsCamera => !kIsWeb && !(_isAndroid && _started);

  /// Androidは、画面が見えている間に始める決まり。通話を始める操作の直後に呼ぶ。
  Future<void> start({required bool camera, required String title, required String text}) async {
    if (_on) return;
    _on = true;
    if (!_isAndroid) return; // iPhoneは、Info.plistの指定だけで音声が続く
    try {
      final started = await _channel.invokeMethod<bool>('start', {
        'camera': camera,
        'title': title,
        'text': text,
      });
      _started = _on && (started ?? false);
    } on Object catch (error) {
      // 画面をつけている間は、通話を続けられる
      debugPrint('could not keep the call in the background: $error');
    }
  }

  Future<void> stop() async {
    if (!_on) return;
    _on = _started = false;
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } on Object catch (error) {
      debugPrint('could not stop the background call: $error');
    }
  }
}
