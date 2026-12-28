import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_assist/devices/background.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('remote_assist/call');
  final calls = <String>[];
  Object? answer = true;

  setUp(() {
    calls.clear();
    answer = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        calls.add(call.method);
        if (answer is Exception) throw answer! as Exception;
        return answer;
      },
    );
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  Future<void> start(BackgroundCall call) => call.start(camera: true, title: '通話中', text: '');

  test('Androidでは、通話の間だけ動かし、カメラの映像も続ける', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final call = BackgroundCall();
    expect(call.stopsCamera, isTrue);
    await start(call);
    await start(call); // 状態が変わるたびに呼ばれても、1回だけ始める
    expect(call.stopsCamera, isFalse);
    await call.stop();
    await call.stop();
    expect(calls, ['start', 'stop']);
    expect(call.stopsCamera, isTrue);
  });

  test('Androidに断られても通話は続け、カメラが止まることを相手に伝える', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    for (final refusal in [false, PlatformException(code: 'error')]) {
      answer = refusal;
      final call = BackgroundCall();
      await start(call);
      expect(call.stopsCamera, isTrue);
    }
  });

  test('iPhoneでは、いつもカメラが止まる', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final call = BackgroundCall();
    await start(call);
    await call.stop();
    expect(call.stopsCamera, isTrue);
    expect(calls, isEmpty);
  });
}
