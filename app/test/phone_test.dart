import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_assist/devices/phone.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const webrtc = MethodChannel('FlutterWebRTC.Method');

  /// 開いたカメラの向きと、止めた映像。
  final log = <String>[];
  String? broken;

  setUp(() {
    log.clear();
    broken = null;
    var count = 0;
    messenger.setMockMethodCallHandler(webrtc, (call) async {
      switch (call.method) {
        case 'getUserMedia':
          final arguments = call.arguments as Map<Object?, Object?>;
          final constraints = arguments['constraints']! as Map<Object?, Object?>;
          final facing = '${constraints['video']}'.contains('user') ? 'front' : 'back';
          log.add('open $facing');
          if (facing == broken) throw PlatformException(code: 'error');
          count++;
          return {
            'streamId': 'stream$count',
            'audioTracks': <Object>[],
            'videoTracks': [
              {'id': 'track$count', 'label': facing, 'kind': 'video', 'enabled': true},
            ],
          };
        case 'trackDispose':
          log.add('close ${(call.arguments as Map<Object?, Object?>)['trackId']}');
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(webrtc, null);
    debugDefaultTargetPlatformOverride = null;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  test('配信を始める前の確認画面でも、カメラの前後を切り替えられる', () async {
    final camera = PhoneCamera();
    final back = await camera.open();
    final front = await camera.switchCamera();
    expect(front, isNot(same(back)));
    expect(front.mediaStreamTrack.label, 'front');
    expect(log, ['open back', 'close track1', 'open front']); // 前のカメラを止めてから開く
    expect((await camera.switchCamera()).mediaStreamTrack.label, 'back');
  });

  test('もう一方のカメラを開けなければ、元のカメラに戻す', () async {
    final camera = PhoneCamera();
    await camera.open();
    broken = 'front';
    expect((await camera.switchCamera()).mediaStreamTrack.label, 'back');
    broken = null;
    expect((await camera.switchCamera()).mediaStreamTrack.label, 'front');
  });

  test('iPhoneでは、使用許可の確認の窓が閉じきるのを待つ', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    var ready = false;
    await untilPromptCanShow();

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final waiting = untilPromptCanShow().then((_) => ready = true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(ready, isFalse);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await waiting;
    expect(ready, isTrue);
  });

  test('窓が閉じたと伝わらなくても、いつまでも待たない', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await untilPromptCanShow(patience: const Duration(milliseconds: 10));
  });

  test('iPhone以外では待たない', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await untilPromptCanShow();
  });
}
