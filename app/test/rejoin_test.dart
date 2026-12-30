// 通話が切れてから、入り直すまで。入り直すのはアプリだけで、マイクを放さず、二重に入らないことを確かめる。
import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStreamTrack;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:remote_assist/call/call_controller.dart';
import 'package:remote_assist/core/api_client.dart';
import 'package:remote_assist/core/server_link.dart';
import 'package:remote_assist/devices/devices.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final rooms = <_Room>[];
  late _Microphone microphone;
  late Completer<void>? publishing;

  Future<CallController> calling({bool online = true}) async {
    rooms.clear();
    microphone = _Microphone();
    publishing = null;
    final call = CallController(
      api: ApiClient(
        baseUrl: 'http://localhost',
        client: MockClient(
          (request) async => http.Response(
            jsonEncode({
              'broadcast_id': 'b_1',
              'role': 'supporter',
              'livekit_url': 'ws://localhost:1',
              'token': 't',
              'keep_recording': false,
              'keep_captions': false,
            }),
            200,
          ),
        ),
      ),
      link: ServerLink((_) async => online),
      me: 'me',
      language: 'ja',
      devices: CallDevices(
        camera: _Camera(),
        microphone: microphone,
        speaker: _Speaker(),
        alerts: _Alerts(),
      ),
      pushToTalk: false,
      holdMicWhilePlaying: true,
      broadcastId: 'b_1',
      openRoom: (_) {
        final room = _Room(microphone.happened, publishing);
        rooms.add(room);
        return room;
      },
    );
    await call.prepare();
    await pumpEventQueue();
    expect(call.phase, isNot(CallPhase.connecting));
    return call;
  }

  test('部品が入り直そうとしたら、代わりにアプリが1回だけ入り直す', () async {
    final call = await calling();
    call.onEvent(const RoomReconnectingEvent());
    expect(call.isCutOff, isTrue);
    await pumpEventQueue();
    await pumpEventQueue();
    expect(call.isCutOff, isFalse);
    expect(rooms, hasLength(2));
    expect((rooms.first.closed, rooms.last.closed), (true, false));
    // 前の接続を閉じて録音が止まってから、次に送る前に、録音を続ける
    expect(microphone.happened, ['送った', '閉じた', '録音を続けた', '送った']);
    expect(microphone.track.stops, 0);
    await call.hangUp();
    await call.closed;
    expect(microphone.happened.last, '録音を止めた');
  });

  test('声を送り直している途中でまた切れても、二重に入らない', () async {
    final call = await calling();
    final first = publishing = Completer<void>();
    call.onEvent(const RoomReconnectingEvent());
    await pumpEventQueue();
    expect(rooms, hasLength(2));
    expect(call.isCutOff, isTrue); // 声を送れるまでは、戻ったことにしない
    publishing = null;
    call.onEvent(const RoomReconnectingEvent());
    await pumpEventQueue();
    await pumpEventQueue();
    expect(rooms, hasLength(3));
    expect(call.isCutOff, isFalse);
    first.completeError(TrackPublishException()); // 前の回の失敗が、後から分かる
    await pumpEventQueue();
    expect(call.isCutOff, isFalse);
    expect(rooms, hasLength(3));
    expect(rooms.map((room) => room.closed), [true, true, false]);
    await call.hangUp();
    await call.closed;
    expect(rooms.last.closed, isTrue);
  });

  test('圏外の間に通話を終えると、続けていた録音も止める', () async {
    final call = await calling(online: false);
    await call.link.check();
    call.onEvent(const RoomReconnectingEvent());
    await pumpEventQueue();
    expect(microphone.happened.last, '録音を続けた');
    expect(rooms, hasLength(1)); // 圏外の間は、入り直さない
    await call.hangUp();
    await call.closed;
    await pumpEventQueue();
    expect(microphone.happened.last, '録音を止めた');
    expect((microphone.track.stops, rooms.length), (1, 1));
    call.link.dispose();
  });
}

class _Room extends Fake implements Room {
  _Room(this.happened, this.publishing);

  final List<String> happened;
  final Completer<void>? publishing;
  final _events = EventsEmitter<RoomEvent>();
  bool closed = false;

  @override
  late final LocalParticipant localParticipant = _Me(this);

  @override
  EventsListener<RoomEvent> createListener({bool synchronized = false}) =>
      EventsListener(_events, synchronized: synchronized);

  @override
  UnmodifiableMapView<String, RemoteParticipant> get remoteParticipants =>
      UnmodifiableMapView(const {});

  @override
  Future<void> connect(
    String url,
    String token, {
    ConnectOptions? connectOptions,
    RoomOptions? roomOptions,
    FastConnectOptions? fastConnectOptions,
  }) async {}

  @override
  Future<void> disconnect() async {
    if (!closed) happened.add('閉じた');
    closed = true;
  }

  @override
  Future<bool> dispose() async => true;
}

class _Me extends Fake implements LocalParticipant {
  _Me(this._room);

  final _Room _room;

  @override
  final Map<String, LocalTrackPublication> trackPublications = {};

  @override
  Future<LocalTrackPublication<LocalAudioTrack>> publishAudioTrack(
    LocalAudioTrack track, {
    AudioPublishOptions? publishOptions,
  }) async {
    await _room.publishing?.future;
    _room.happened.add('送った');
    return _Publication();
  }
}

class _Publication extends Fake implements LocalTrackPublication<LocalAudioTrack> {}

class _Sound extends Fake implements MediaStreamTrack {
  @override
  bool enabled = true;
}

class _Track extends Fake implements LocalAudioTrack {
  int stops = 0;

  @override
  final MediaStreamTrack mediaStreamTrack = _Sound();

  @override
  Future<bool> unmute({bool stopOnMute = true}) async => false;

  @override
  Future<bool> stop() async => ++stops == 1;

  @override
  Future<bool> dispose() async => true;
}

class _Microphone extends Fake implements AudioInput {
  final track = _Track();
  final happened = <String>[];

  @override
  Future<LocalAudioTrack> open() async => track;

  @override
  Future<void> keepOn() async => happened.add('録音を続けた');

  @override
  Future<void> close() async => happened.add('録音を止めた');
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
