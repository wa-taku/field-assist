import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:remote_assist/call/call_controller.dart';
import 'package:remote_assist/core/api_client.dart';
import 'package:remote_assist/core/server_link.dart';
import 'package:remote_assist/devices/devices.dart';
import 'package:remote_assist/devices/phone.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Camera camera;
  late CallController call;

  setUp(() async {
    camera = _Camera();
    call = CallController(
      api: ApiClient(baseUrl: 'http://localhost'),
      link: ServerLink((_) async => true),
      me: 'me',
      language: 'ja',
      devices: CallDevices(
        camera: camera,
        microphone: _Microphone(),
        speaker: _Speaker(),
        alerts: _Alerts(),
      ),
      pushToTalk: false,
      holdMicWhilePlaying: true,
    );
    await call.prepare();
  });
  tearDown(() => call.dispose());

  test('ほかのアプリがカメラを使うと相手に伝え、空くと開き直す', () async {
    await camera.tell([CameraState.on, CameraState.taken]);
    expect(call.isCameraTaken, isFalse, reason: '一瞬の切れ目では動かない');
    await camera.tell([CameraState.taken]);
    expect(call.isCameraTaken, isTrue);
    expect(call.localVideo, isNull);
    expect(camera.track.muted, isTrue, reason: '止まる直前の映像を、相手に見せ続けない');

    await camera.tell([CameraState.taken, CameraState.free]);
    expect(camera.reopened, 0, reason: '相手のアプリが、カメラを切り替えているだけかもしれない');
    await camera.tell([CameraState.free]);
    expect(camera.reopened, 1);

    await camera.tell([CameraState.on]);
    expect(call.isCameraTaken, isFalse);
    expect(call.localVideo, camera.track);
    expect(camera.track.muted, isFalse);
  });

  test('開き直せなかったときは、間を空けてもう一度試す', () async {
    camera.fails = true;
    await camera.tell(List.filled(6, CameraState.free));
    expect(camera.reopened, 1);
    await camera.tell([CameraState.free]);
    expect(camera.reopened, 2);
    expect(call.isCameraTaken, isTrue);
  });

  test('カメラの前後を切り替えている間の途切れは、数えない', () async {
    camera.opening = Completer();
    final switched = call.switchCamera();
    await camera.tell(List.filled(3, CameraState.free));
    camera.opening!.complete();
    await switched;
    await camera.tell([CameraState.on]);
    expect((call.isCameraTaken, camera.reopened), (false, 0));
  });

  test('つながらなかったときは、カメラを放し終えてから、やり直せるようになる', () async {
    camera.track.closing = Completer();
    var closed = false;
    unawaited(call.closed.then((_) => closed = true));
    final started = call.start(); // テストでは、サーバーにつながらない
    await pumpEventQueue();
    expect((call.phase, call.endReason), (CallPhase.ended, EndReason.connectionLost));
    expect(call.isInHistory, isFalse, reason: '相手と話していないので、何も残っていない');
    expect(closed, isFalse, reason: 'カメラが開いたままだと、次の通話で開けない');
    camera.track.closing!.complete();
    await started;
    await pumpEventQueue();
    expect(closed, isTrue);
  });

  test('Androidだけが、カメラの様子を調べる', () async {
    const channel = EventChannel('remote_assist/camera');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockStreamHandler(channel, null);
    });
    messenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (_, events) => events
          ..success('on')
          ..success('taken')
          ..success('free')
          ..endOfStream(),
      ),
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(await PhoneCamera().states.toList(), CameraState.values);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(await PhoneCamera().states.isEmpty, isTrue);
  });
}

class _Camera implements VideoInput {
  final _states = StreamController<CameraState>();
  final track = _Track();
  int reopened = 0;
  bool fails = false;
  Completer<void>? opening;

  Future<void> tell(List<CameraState> states) async {
    states.forEach(_states.add);
    await pumpEventQueue();
  }

  @override
  bool get canSwitch => true;

  @override
  Stream<CameraState> get states => _states.stream;

  @override
  Future<LocalVideoTrack> open() async => track;

  @override
  Future<LocalVideoTrack> switchCamera() async {
    await opening?.future;
    return track;
  }

  @override
  Future<LocalVideoTrack> reopen() async {
    reopened++;
    if (fails) throw StateError('使用中');
    return track;
  }
}

class _Track extends Fake implements LocalVideoTrack {
  @override
  bool muted = false;

  /// 閉じ終わるまでの間を、テストで作る。
  Completer<void>? closing;

  @override
  Future<bool> mute({bool stopOnMute = true}) async => muted = true;

  @override
  Future<bool> unmute({bool stopOnMute = true}) async => !(muted = false);

  @override
  Future<bool> stop() async {
    await closing?.future;
    return true;
  }

  @override
  Future<bool> dispose() async => true;
}

class _Microphone implements AudioInput {
  @override
  Future<LocalAudioTrack> open() async => _Sound();

  @override
  Future<void> keepOn() async {}

  @override
  Future<void> close() async {}
}

class _Sound extends Fake implements LocalAudioTrack {
  @override
  Future<bool> stop() async => true;

  @override
  Future<bool> dispose() async => true;
}

class _Speaker implements AudioOutput {
  @override
  bool get reachesMicrophone => true;

  @override
  Stream<void> get changes => const Stream.empty();

  @override
  Future<void> start() async {}

  @override
  Future<void> dispose() async {}
}

class _Alerts implements Alerts {
  @override
  void lost() {}

  @override
  void back() {}
}
