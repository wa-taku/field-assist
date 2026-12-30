import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' show LocalVideoTrack, RoomAttemptReconnectEvent;
import 'package:material_ui/material_ui.dart';
import 'package:remote_assist/call/call_controller.dart';
import 'package:remote_assist/core/api_client.dart';
import 'package:remote_assist/core/server_link.dart';
import 'package:remote_assist/devices/devices.dart';
import 'package:remote_assist/devices/hold.dart';
import 'package:remote_assist/l10n/strings.dart';
import 'package:remote_assist/screens/call_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = EventChannel('remote_assist/hold');

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockStreamHandler(channel, null);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('${platform.name}では、電話に出たことと、終わったことが届く', () async {
      debugDefaultTargetPlatformOverride = platform;
      messenger.setMockStreamHandler(
        channel,
        MockStreamHandler.inline(
          onListen: (_, events) => events
            ..success(true)
            ..success(false)
            ..endOfStream(),
        ),
      );
      expect(await watchHold().toList(), [true, false]);
    });
  }

  test('電話を調べられない端末では、何も届かない', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(await watchHold().isEmpty, isTrue);
  });

  CallController call({String? broadcastId, ServerLink? link}) => CallController(
    api: ApiClient(baseUrl: 'http://localhost'),
    link: link ?? ServerLink((_) async => true),
    me: 'me',
    language: 'ja',
    devices: CallDevices(
      camera: _NoDevice(),
      microphone: _NoDevice(),
      speaker: _NoSpeaker(),
      alerts: _Alerts(),
    ),
    pushToTalk: false,
    holdMicWhilePlaying: true,
    broadcastId: broadcastId,
  );

  testWidgets('端末が圏外で、つなぎ直しを始められなくても、オフラインだと出る', (tester) async {
    final link = ServerLink((_) async => false);
    final worker = call(link: link);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([worker, link]),
            builder: (context, _) => callNotice(context, worker) ?? const Text('通話中'),
          ),
        ),
      ),
    );
    await link.check();
    await tester.pump();
    expect(find.text('通話中'), findsOneWidget); // 通話がつながっている間は、出さない
    // このとき部品が出すのは、この知らせだけ
    worker.onEvent(
      const RoomAttemptReconnectEvent(attempt: 1, maxAttemptsRetry: 10, nextRetryDelaysInMs: 0),
    );
    await tester.pump();
    expect(worker.isCutOff, isTrue);
    expect(find.text('オフラインです'), findsOneWidget);
    await worker.hangUp();
    link.dispose();
  });

  testWidgets('電話に出ている間だけ、自分の画面に保留中と出る', (tester) async {
    final worker = call();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: Scaffold(
          body: ListenableBuilder(
            listenable: worker,
            builder: (context, _) => callNotice(context, worker) ?? const Text('通話中'),
          ),
        ),
      ),
    );
    expect(find.text('通話中'), findsOneWidget);
    worker
      ..setOnHold(true)
      ..setOnHold(true);
    await tester.pump();
    expect(find.text('保留中です'), findsOneWidget);
    expect(find.textContaining('長引くと'), findsNothing);
    worker.setOnHold(false);
    await tester.pump();
    expect(find.text('通話中'), findsOneWidget);
    // 知らせ続けるタイマーが残っていると、ここで失敗する
    worker.dispose();
  });
}

class _NoDevice implements VideoInput, AudioInput {
  @override
  bool get canSwitch => false;

  @override
  Future<Never> open() => throw UnimplementedError();

  @override
  Future<void> keepOn() async {}

  @override
  Future<void> close() async {}

  @override
  Future<LocalVideoTrack> switchCamera() => throw UnimplementedError();

  @override
  Stream<CameraState> get states => const Stream.empty();

  @override
  Future<LocalVideoTrack> reopen() => throw UnimplementedError();
}

class _NoSpeaker implements AudioOutput {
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
