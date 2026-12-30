// 配信を始めるとき、見始めるときの失敗。カメラを放し、理由を出せるかを確かめる。
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:remote_assist/call/call_controller.dart';
import 'package:remote_assist/core/api_client.dart';
import 'package:remote_assist/core/server_link.dart';
import 'package:remote_assist/devices/devices.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  CallController calling(MockClient client, {String? broadcastId, _Microphone? microphone}) =>
      CallController(
        api: ApiClient(baseUrl: 'http://localhost', client: client),
        link: ServerLink((_) async => true),
        me: 'me',
        language: 'ja',
        devices: CallDevices(
          camera: _Camera(),
          microphone: microphone ?? _Microphone(),
          speaker: _Speaker(),
          alerts: _Alerts(),
        ),
        pushToTalk: false,
        holdMicWhilePlaying: true,
        broadcastId: broadcastId,
      );

  http.Response refused(int status, String code) => http.Response('{"detail":"$code"}', status);

  final failures = <(String, Future<http.Response> Function(), EndReason)>[
    ('圏外', () async => throw http.ClientException('offline'), EndReason.connectionLost),
    ('サーバーの不具合', () async => http.Response('oops', 500), EndReason.connectionLost),
    ('混雑', () async => refused(503, 'server_unavailable'), EndReason.connectionLost),
    ('形の違う返事', () async => http.Response('{}', 200), EndReason.connectionLost),
    ('別のサーバー', () async => http.Response('<html>', 200), EndReason.connectionLost),
    ('終わった配信', () async => refused(409, 'broadcast_ended'), EndReason.broadcastEnded),
    ('先客', () async => refused(409, 'broadcast_busy'), EndReason.busy),
    ('翻訳の満員', () async => refused(503, 'translation_full'), EndReason.translationFull),
    ('期限切れ', () async => refused(401, 'sign_in_required'), EndReason.signInRequired),
    ('録画の不具合', () async => refused(503, 'recording_unavailable'), EndReason.recordingUnavailable),
  ];
  for (final (name, reply, reason) in failures) {
    test('$nameで入れないときは、理由を伝えてマイクを放す', () async {
      final microphone = _Microphone();
      final call = calling(MockClient((_) => reply()), broadcastId: 'b_1', microphone: microphone);
      await call.prepare();
      expect((call.phase, call.endReason), (CallPhase.ended, reason));
      await call.closed;
      expect(microphone.track.stops, 1);
      call.dispose();
    });
  }

  test('つないでいる途中で抜けると、後からできた席も空ける', () async {
    final sent = <String>[], joining = Completer<void>();
    final call = calling(
      MockClient((request) async {
        sent.add(request.url.path.split('/').last);
        if (!request.url.path.endsWith('/join')) return http.Response('', 204);
        await joining.future;
        return http.Response(
          jsonEncode({
            'broadcast_id': 'b_1',
            'role': 'supporter',
            'livekit_url': 'ws://localhost:1',
            'token': 't',
            'keep_recording': false,
            'keep_captions': false,
          }),
          200,
        );
      }),
      broadcastId: 'b_1',
    );
    final prepared = call.prepare();
    await pumpEventQueue();
    expect(call.phase, CallPhase.connecting);
    unawaited(call.hangUp());
    unawaited(call.hangUp()); // 続けて押しても、1回分しか動かない
    await pumpEventQueue();
    joining.complete();
    await prepared;
    await pumpEventQueue();
    expect(sent.first, 'join');
    expect(sent.last, 'leave');
    expect((call.phase, call.endReason), (CallPhase.ended, EndReason.hungUp));
    call.dispose();
  });
}

class _Track extends Fake implements LocalAudioTrack {
  int stops = 0;

  @override
  Future<bool> stop() async => ++stops == 1;

  @override
  Future<bool> dispose() async => true;
}

class _Microphone extends Fake implements AudioInput {
  final track = _Track();

  @override
  Future<LocalAudioTrack> open() async => track;

  @override
  Future<void> keepOn() async {}

  @override
  Future<void> close() async {}
}

class _Camera extends Fake implements VideoInput {}

class _Speaker extends Fake implements AudioOutput {
  @override
  Stream<void> get changes => const Stream.empty();

  @override
  bool get reachesMicrophone => true;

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
