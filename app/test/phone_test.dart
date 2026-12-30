import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:remote_assist/devices/phone.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const webrtc = MethodChannel('FlutterWebRTC.Method');

  /// 開いたカメラの向きと、止めた映像。
  final log = <String>[];
  String? broken;

  const permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
  const microphone = 7; // 部品の中での、マイクの番号
  final granted = <int>{};
  Completer<void>? answering;

  setUp(() {
    log.clear();
    broken = null;
    granted.clear();
    answering = null;
    var asking = false;
    messenger.setMockMethodCallHandler(permissions, (call) async {
      if (call.method == 'checkPermissionStatus') return granted.contains(call.arguments) ? 1 : 0;
      // 本物の部品も、確認の窓が出ている間に、また求めると失敗する
      if (asking) throw PlatformException(code: 'PermissionHandler.PermissionManager');
      asking = true;
      await answering?.future;
      asking = false;
      final asked = (call.arguments as List<Object?>).cast<int>();
      log.add('ask');
      granted.addAll(asked);
      return {for (final p in asked) p: 1};
    });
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
    messenger
      ..setMockMethodCallHandler(webrtc, null)
      ..setMockMethodCallHandler(permissions, null);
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

  test('写真のカメラを切り替えている途中で閉じても、開いたままにしない', () async {
    final photo = PhonePhoto();
    await photo.open();
    final switched = photo.switchCamera();
    final closed = photo.close();
    await switched;
    await closed;
    expect(log.where((l) => l.startsWith('open')), ['open back', 'open front']);
    expect(log.where((l) => l.startsWith('close')).toSet(), {'close track1', 'close track2'});
    expect(log.last, 'close track2');
  });

  test('使用許可は、確認の窓が出ている間にまた求めても、同じ答えを待つ', () async {
    answering = Completer();
    final both = Future.wait([
      askPermission(Permission.microphone),
      askPermission(Permission.microphone),
    ]);
    await pumpEventQueue();
    answering!.complete();
    expect(await both, [true, true]);
    expect(granted, {microphone});
    expect(await askPermission(Permission.microphone), isTrue);
    expect(log, ['ask'], reason: '許可済みなら、求めない');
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
