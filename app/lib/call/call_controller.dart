import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:livekit_client/livekit_client.dart';

import '../core/api_client.dart';
import '../core/languages.dart';
import '../core/server_link.dart';
import '../devices/compact_text.dart';
import '../devices/devices.dart';
import 'audio_policy.dart';
import 'caption.dart';
import 'still.dart';

enum CallPhase {
  /// カメラとマイクを準備している。
  preparing,

  /// カメラやマイクを使えない。
  deviceUnavailable,

  /// 配信前の確認。
  preview,
  connecting,

  /// 配信中で、支援者を待っている。
  waiting,
  talking,
  reconnecting,
  ended,
}

enum EndReason {
  hungUp,
  broadcastEnded,
  busy,
  translationFull,
  openedElsewhere,
  connectionLost,
  signInRequired,
  recordingUnavailable,
}

enum RecordingStatus {
  /// この配信は録画しない。
  none,

  /// 支援者が入ると始まる。
  waiting,
  starting,
  on,

  /// 始まるはずの時間を過ぎても、録画されていない。
  failed,
}

enum TranslationStatus {
  /// 相手がいない。
  none,
  sameLanguage,
  preparing,
  on,
  off,

  /// 翻訳が失敗し、つなぎ直している。
  stopped,
}

/// 1回の通話。配信者と支援者のどちらも、この1つのクラスで扱う。
class CallController extends ChangeNotifier {
  /// [broadcastId] を渡すとその配信に支援者として入り、渡さなければ配信を始める。
  CallController({
    required this.api,
    required this.link,
    required this.me,
    required this.language,
    required this.devices,
    required this.pushToTalk,
    required this.holdMicWhilePlaying,
    String? broadcastId,
    @visibleForTesting this.openRoom = _openRoom,
  }) : _broadcastId = broadcastId,
       isBroadcaster = broadcastId == null,
       captions = CaptionLog(me: me, language: language);

  /// 切れてから入り直すまでの待ち時間（秒）。サーバーが配信を終えるまでの猶予に合わせる。
  static const _retrySeconds = [1, 2, 4, 8, 8, 8, 8, 8];

  /// 録画が始まるまでに待つ時間。過ぎたら、録画できていないと知らせる。
  static const _recordingPatience = Duration(seconds: 20);

  /// 再生の終わりの通知より、実際の音はわずかに遅れて止まる。
  static const _playbackTail = Duration(milliseconds: 200);

  /// 発言が伝わらなかったことを知らせておく時間。
  static const _noticeTime = Duration(seconds: 6);

  /// 保留中だと、くり返し伝える間隔。後から入った相手にも伝わる。
  static const _holdInterval = Duration(seconds: 3);

  /// 保留中の相手から何も届かないとき、保留中と出し続ける時間。
  ///
  /// iPhoneは、電話の間アプリを止めるので、続けて伝えられない。しばらくすると、通話からも抜ける。
  static const _holdPatience = Duration(seconds: 30);

  /// 保留中や圏外のまま抜けた相手と、圏外の自分が戻るのを待つ時間。
  ///
  /// サーバーは、60秒の猶予の後、10秒ごとの見回りで配信を終える。
  static const _returnPatience = Duration(seconds: 75);

  /// 一瞬の途切れでは合図を鳴らさないように、続くのを待つ時間。
  static const _alertDelay = Duration(seconds: 2);

  /// 届いている映像が止まっていないかを確かめる間隔。2回続けて進んでいなければ、止まったとみなす。
  static const _videoInterval = Duration(seconds: 2);

  /// 支援者がAIに画像を送ったことを、配信者に知らせておく時間。
  static const _askedTime = Duration(seconds: 10);

  final ApiClient api;

  /// サーバーに届くか。圏外から戻ったら、待たずにつなぎ直す。
  final ServerLink link;
  final String me;
  final String language;
  final CallDevices devices;
  final bool pushToTalk;
  final bool holdMicWhilePlaying;
  final bool isBroadcaster;
  final CaptionLog captions;

  @visibleForTesting
  final Room Function(RoomOptions options) openRoom;
  static Room _openRoom(RoomOptions options) => Room(roomOptions: options);

  String? _broadcastId;
  Room? _room;
  EventsListener<RoomEvent>? _events;
  LocalVideoTrack? _camera;
  Future<void>? _switching;
  LocalAudioTrack? _microphone;
  StreamSubscription<void>? _speakerChanges;

  CallPhase _phase = CallPhase.preparing;
  EndReason? _endReason;
  DateTime? _talkingSince;
  bool _muted = false;
  bool _cameraPaused = false;

  /// ほかのアプリに使われて、カメラが止まっている。
  bool _cameraLost = false;
  StreamSubscription<CameraState>? _cameraStates;

  /// カメラが止まっている、または開き直せると、続けて知らされた回数。
  int _cameraStops = 0;
  int _cameraFrees = 0;
  bool _pressed = false;
  bool _translate = true;
  final _names = <String, String>{}; // 抜けた人の字幕にも名前を出すために、覚えておく
  bool _disposed = false;

  /// 入り直した回数。入る途中でまた切れたとき、前の回をやめるために数える。
  int _rejoins = 0;
  final _closed = Completer<void>();

  /// 相手と話したことがある。
  bool _talked = false;
  Retention _retention = const Retention();
  CallContext _about = const CallContext();
  bool _portrait = false;

  /// 翻訳音声が再生中の話し手。
  final Set<String> _playing = {};
  final Map<String, Timer> _tails = {};

  /// 話している途中で、相手の訳が流れ始めた。
  bool _talkingOver = false;

  /// 話すために、相手の訳の音を消している。
  bool _interrupted = false;
  Timer? _notice;

  /// サーバーと会社が、AIへの質問を認めている。
  bool _assist = false;
  Timer? _asked;
  Timer? _recordingCheck;

  /// 自分が電話などで話せない間、相手にくり返し伝える。
  Timer? _holdReminder;

  /// 保留中の相手と、その表示をやめる時刻。
  final Map<String, Timer> _held = {};

  /// 通信が切れたまま抜けて、戻るのを待っている相手。
  final Map<String, Timer> _gone = {};

  /// 自分の通信が切れてから、あきらめるまで。
  Timer? _giveUp;

  /// 自分か相手の通信が切れていることを、合図で知らせるまでの待ち。
  Timer? _alert;

  /// 合図で知らせた。
  bool _alerted = false;

  /// 切れているのは、自分の通信。
  bool _ownLoss = false;

  Timer? _videoWatch;
  num? _frames;
  int _videoStops = 0;

  /// 受信を頼んで、まだ届いていないトラック。
  final Set<String> _requested = {};

  /// いま再生してよいトラック。
  Set<String> _playable = const {};

  // ---- 画面が使う状態 ----

  CallPhase get phase => _phase;
  EndReason? get endReason => _endReason;
  DateTime? get talkingSince => _talkingSince;
  LocalVideoTrack? get localVideo => _cameraLost ? null : _camera;

  /// ほかのアプリがカメラを使っているので、映像を送れない。
  bool get isCameraTaken => _cameraLost;

  Iterable<RemoteParticipant> get peers =>
      _room?.remoteParticipants.values.where((p) => p.kind == ParticipantKind.STANDARD) ?? const [];

  RemoteParticipant? get _interpreter =>
      _room?.remoteParticipants.values.where((p) => p.kind == ParticipantKind.AGENT).firstOrNull;

  /// 配信者のカメラの映像。支援者の画面に出す。
  VideoTrack? get remoteVideo {
    for (final peer in peers) {
      for (final publication in peer.videoTrackPublications) {
        final track = publication.track;
        if (track != null && !publication.muted) return track;
      }
    }
    return null;
  }

  String nameOf(String identity) => _names[identity] ?? '';

  TranslationStatus get translation {
    if (peers.isEmpty) return TranslationStatus.none;
    if (peers.every((p) => sameSpeech(p.attributes['language'], language))) {
      return TranslationStatus.sameLanguage;
    }
    if (!_translate) return TranslationStatus.off;
    return switch (_interpreter?.attributes['translation']) {
      'on' => TranslationStatus.on,
      'off' => TranslationStatus.off,
      'error' => TranslationStatus.stopped,
      _ => TranslationStatus.preparing,
    };
  }

  /// カメラとマイクを手放し終えたとき。同じ端末で、次の通話を始められる。
  Future<void> get closed => _closed.future;

  /// 終わった通話の録画か字幕を、履歴で見られるか。
  ///
  /// 途中で抜けた支援者には、配信が終わるまで出ないので、案内しない。
  bool get isInHistory =>
      _talked &&
      (_retention.recording || (_retention.captions && captions.items.isNotEmpty)) &&
      (_endReason == EndReason.broadcastEnded || (isBroadcaster && _endReason == EndReason.hungUp));

  /// 字幕を残す配信か。
  bool get keepsCaptions => _retention.captions;

  RecordingStatus get recording {
    if (!_retention.recording) return RecordingStatus.none;
    if (_room?.isRecording ?? false) return RecordingStatus.on;
    final since = _talkingSince;
    if (since == null) return RecordingStatus.waiting;
    return DateTime.now().difference(since) < _recordingPatience
        ? RecordingStatus.starting
        : RecordingStatus.failed;
  }

  /// 本物の翻訳ではなく、動作確認用の決まった文が返っている。
  bool get isFakeTranslation => _interpreter?.attributes['engine'] == 'fake';

  MicState get mic => micState(
    muted: _muted,
    pushToTalk: pushToTalk,
    pressed: _pressed,
    translationPlaying: _playing.isNotEmpty,
    speakerReachesMic: devices.speaker.reachesMicrophone,
    holdWhilePlaying: holdMicWhilePlaying,
    talkingOver: _talkingOver || _interrupted,
  );

  /// 自分が電話などに出ていて、話せない。
  bool get isOnHold => _holdReminder != null;

  /// 相手が電話などに出ていて、話せない。そのために抜けて、戻るのを待っている間も含む。
  bool get isPeerOnHold =>
      peers.isEmpty ? _held.isNotEmpty : peers.every((p) => _held.containsKey(p.identity));

  /// 自分の通信が切れていて、声も映像も相手に届かない。
  bool get isCutOff => _phase == CallPhase.reconnecting;

  /// 相手の通信が切れていて、声が届かない。そのために抜けて、戻るのを待っている間も含む。
  ///
  /// 自分が切れている間は、相手のことは分からない。電話中のiPhoneも通信が止まるので、保留を優先する。
  bool get isPeerLost =>
      (_phase == CallPhase.waiting || _phase == CallPhase.talking) &&
      !isPeerOnHold &&
      (peers.isEmpty ? _gone.isNotEmpty : peers.every(_isLost));

  static bool _isLost(Participant participant) =>
      participant.connectionQuality == ConnectionQuality.lost;

  /// 見えている映像が、いまの様子ではない。
  bool get isVideoFrozen => !isBroadcaster && (_videoStops > 1 || isCutOff || isPeerLost);

  /// 自分の声が届いているか。
  bool get isHeard => mic == MicState.open && (_room?.localParticipant?.isSpeaking ?? false);

  /// 直前の発言が伝わらなかったので、もう一度話してもらう。
  bool get shouldSpeakAgain => _notice != null;

  /// 映像の1枚について、AIに質問できるか。
  ///
  /// 保留中は使えない。電話に出ている配信者は、画像を送ったという知らせを見られず、iPhoneでは映像も止まる。
  bool get canAsk =>
      !isBroadcaster &&
      _assist &&
      _phase == CallPhase.talking &&
      !isOnHold &&
      !isPeerOnHold &&
      !isPeerLost;

  /// 支援者が、配信している映像の1枚をAIに送った。
  bool get wasAsked => _asked != null;

  // ---- 操作 ----

  Future<ui.Image> captureVideo() async {
    final track = remoteVideo;
    // 質問の画面を開いている間に、保留になることもある。届いた答えは残し、撮り直しだけを止める
    if (track == null || isPeerOnHold) throw StateError('no video to capture');
    return captureStill(track);
  }

  Stream<AnswerPart> ask(Uint8List image, String question) =>
      api.ask(_broadcastId!, image: image, question: question);

  Future<void> prepare() async {
    _setPhase(CallPhase.preparing);
    try {
      if (isBroadcaster) {
        _camera ??= await devices.camera.open();
        _cameraStates ??= devices.camera.states.listen(_onCameraState);
      }
      _microphone ??= await devices.microphone.open();
      _speakerChanges ??= devices.speaker.changes.listen((_) => _refresh());
      await devices.speaker.start();
    } on Object catch (error) {
      debugPrint('could not open the devices: $error');
      if (_disposed) return _closeDevices();
      _setPhase(CallPhase.deviceUnavailable);
      return;
    }
    if (_disposed) return _closeDevices();
    if (isBroadcaster) {
      _setPhase(CallPhase.preview);
    } else {
      await start();
    }
  }

  /// 配信者が始めるときは、残すもの、端末の向き、作業の背景を渡す。支援者は、配信者の設定に従う。
  Future<void> start({
    Retention retention = const Retention(),
    bool portrait = false,
    CallContext about = const CallContext(),
  }) async {
    _retention = retention;
    _about = about;
    _portrait = portrait;
    _setPhase(CallPhase.connecting);
    try {
      await _connect();
    } on ApiException catch (error) {
      await _finish(_reasonFor(error) ?? EndReason.connectionLost);
    } on Object catch (error) {
      debugPrint('could not connect: $error');
      await _finish(EndReason.connectionLost);
    }
  }

  Future<void> hangUp() {
    setOnHold(false); // 相手が、戻るのを待たないように
    return _finish(EndReason.hungUp);
  }

  Future<void> toggleMute() async {
    final publication = _room?.localParticipant?.audioTrackPublications.firstOrNull;
    _muted = !_muted;
    _refresh();
    // 相手の画面にも、マイクを止めていることが伝わる
    await (_muted ? publication?.mute(stopOnMute: false) : publication?.unmute(stopOnMute: false));
    _refresh();
  }

  /// アプリが見えない間にカメラが止まる端末で、映像が届いていないことを相手に伝える。
  ///
  /// 伝えないと、相手には止まる直前の映像が出たままになり、いまの様子だと思わせてしまう。
  Future<void> pauseCamera(bool paused) async {
    if (_cameraPaused == paused) return;
    _cameraPaused = paused;
    await _applyCameraPause();
  }

  Future<void> _applyCameraPause() async {
    final camera = _camera;
    final paused = _cameraPaused || _cameraLost;
    if (camera == null || camera.muted == paused) return;
    await (paused ? camera.mute(stopOnMute: false) : camera.unmute(stopOnMute: false));
  }

  /// ほかのアプリがカメラを使うと、映像はそのまま止まり、空いても戻らない。
  ///
  /// 止まっている間は、[pauseCamera] と同じように相手に伝え、空いたら開き直す。
  void _onCameraState(CameraState state) {
    if (_camera == null || _switching != null || _phase == CallPhase.ended) return;
    _cameraStops = state == CameraState.on ? 0 : _cameraStops + 1;
    _cameraFrees = state == CameraState.free ? _cameraFrees + 1 : 0;
    // 一瞬の切れ目で動かないように、2回続くのを待つ
    final lost = _cameraStops > 1 || (_cameraLost && _cameraStops > 0);
    if (_cameraLost != lost) {
      _cameraLost = lost;
      unawaited(_applyCameraPause());
      _refresh();
    }
    if (_cameraFrees < 2) return;
    _cameraFrees = -3; // 開き直せなかったときは、少し待ってからもう一度試す
    unawaited(_change(devices.camera.reopen));
  }

  /// 電話などで話せなくなった、または話せるようになった。相手の画面にも出す。
  void setOnHold(bool onHold) {
    if (isOnHold == onHold || _phase == CallPhase.ended) return;
    _holdReminder?.cancel();
    _holdReminder = onHold ? Timer.periodic(_holdInterval, (_) => _tellHold()) : null;
    _tellHold();
    _refresh();
  }

  void _tellHold() {
    if (_phase == CallPhase.reconnecting) return; // つながったときに、あらためて伝える
    final sent = _room?.localParticipant?.publishData(
      utf8.encode(isOnHold ? 'on' : 'off'),
      reliable: true,
      topic: 'hold',
    );
    unawaited(sent?.catchError((Object error) => debugPrint('could not tell the hold: $error')));
  }

  /// 相手の訳の再生を消して、話せるようにする。訳は字幕で読める。
  void interrupt() {
    if (_playing.isEmpty) return;
    _interrupted = true;
    _refresh();
  }

  void pressToTalk(bool pressed) {
    if (_pressed == pressed) return;
    _pressed = pressed;
    _refresh();
  }

  /// 切り替えている間に、もう一度押されても何もしない。
  Future<void> switchCamera() => _change(devices.camera.switchCamera);

  Future<void> _change(Future<LocalVideoTrack> Function() next) =>
      _switching ??= _changeCamera(next).whenComplete(() => _switching = null);

  Future<void> _changeCamera(Future<LocalVideoTrack> Function() next) async {
    final before = _camera;
    if (before == null) return;
    try {
      _camera = await next();
    } on Object catch (error) {
      debugPrint('could not change the camera: $error');
    }
    _refresh();
    if (_camera != before) await before.dispose();
  }

  /// 翻訳のオンとオフ。通話している全員に効く。
  Future<void> setTranslation(bool on) async {
    // エージェントに届かなくても、自分の端末ではすぐ原音に戻す
    _translate = on;
    _refresh();
    final interpreter = _interpreter;
    if (interpreter == null) return;
    try {
      await _room?.localParticipant?.performRpc(
        PerformRpcParams(
          destinationIdentity: interpreter.identity,
          method: 'set_translation',
          payload: on ? 'on' : 'off',
        ),
      );
    } on Object catch (error) {
      debugPrint('could not switch the translation: $error');
    }
  }

  @override
  void dispose() {
    if (_phase != CallPhase.ended) unawaited(_finish(EndReason.hungUp));
    _disposed = true;
    super.dispose();
  }

  // ---- 接続 ----

  Future<void> _connect() async {
    final id = _broadcastId;
    final connection = id == null
        ? await api.startBroadcast(
            language,
            retention: _retention,
            portrait: _portrait,
            about: _about,
          )
        : await api.join(id, language);
    _broadcastId = connection.broadcastId;
    _retention = Retention(recording: connection.keepRecording, captions: connection.keepCaptions);
    _assist = connection.assist;
    if (_phase == CallPhase.ended) {
      _reportEnd();
      throw StateError('ended while connecting');
    }
    final room = openRoom(
      const RoomOptions(
        adaptiveStream: true,
        dynacast: true,
        // つなぎ直しでも同じカメラとマイクを使うので、切断時に止めない
        stopLocalTrackOnUnpublish: false,
      ),
    );
    final events = room.createListener()..listen(onEvent);
    try {
      // 自分向けでない翻訳音声まで聞こえないよう、受信するものは自分で選ぶ
      await room.connect(
        connection.url,
        connection.token,
        connectOptions: const ConnectOptions(
          autoSubscribe: false,
          // 送りと受けを1つの接続にまとめると、相手の映像が2〜3秒に1枚しか映らない（livekit_client 2.16.0とLiveKit 1.14.1で確認）
          singlePeerConnection: false,
        ),
      );
      if (_phase == CallPhase.ended) throw StateError('ended while connecting');
      _room = room;
      _events = events;
      await _switching; // 切り替えで止まる前の映像を送らないように
      await room.localParticipant!.publishAudioTrack(_microphone!);
      // つなぎ直している間に切り替えていれば、ここで合わせる
      await (_muted
          ? _microphone!.mute(stopOnMute: false)
          : _microphone!.unmute(stopOnMute: false));
      if (_camera != null) await room.localParticipant!.publishVideoTrack(_camera!);
      await _applyCameraPause();
      if (_room != room) throw StateError('cut off while joining');
    } on Object {
      if (_room == room) _room = _events = null;
      await _closeRoom(room, events);
      rethrow;
    }
    _phase = CallPhase.waiting;
    if (isOnHold) _tellHold();
    _onBack();
    _refresh();
  }

  /// 通信が切れて、つなぎ直している。
  void _onCutOff() {
    unawaited(_hurryBack());
    if (_giveUp == null) captions.onCutOff();
    _giveUp ??= Timer.periodic(_returnPatience, (timer) {
      if (link.offline) unawaited(_finish(EndReason.connectionLost));
    });
    _setPhase(CallPhase.reconnecting);
  }

  /// 圏外から戻ってもつながらなければ、すぐに入り直す。
  ///
  /// LiveKitの部品は間を空けて試すので、任せると10秒以上かかることがある。
  Future<void> _hurryBack() async {
    final room = _room;
    // 圏外なのか、通話の接続だけが切れたのかを確かめる
    if (room == null || await link.check()) return;
    while (link.offline) {
      if (!isCutOff) return;
      await Future.any([link.nextOnline, closed]);
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    if (isCutOff && _room == room) await _onDisconnected(null, retrySeconds: [0, ..._retrySeconds]);
  }

  /// つながり直した。切れている間に話されたことを、文字で受け取る。
  void _onBack() {
    final wasCutOff = _giveUp != null;
    _giveUp?.cancel();
    _giveUp = null;
    if (wasCutOff) unawaited(_fetchMissed());
  }

  Future<void> _fetchMissed() async {
    // 入り直した直後は、翻訳の係がまだ見えないことがある
    for (var tries = 0; tries < 5; tries++) {
      final room = _room, interpreter = _interpreter;
      if (room == null || isCutOff) return; // 次につながったときに、あらためて受け取る
      if (interpreter != null) {
        try {
          await room.localParticipant?.performRpc(
            PerformRpcParams(
              destinationIdentity: interpreter.identity,
              method: 'missed_captions',
              payload: '',
            ),
          );
          return;
        } on Object catch (error) {
          debugPrint('could not get the missed captions: $error');
        }
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  static Future<void> _closeRoom(Room? room, EventsListener<RoomEvent>? events) async {
    await events?.dispose();
    // 残しておくと、部品がマイクとカメラまで閉じ、入り直しても声と映像が届かない。閉じるのは [_closeDevices]
    room?.localParticipant?.trackPublications.clear();
    await room?.disconnect();
    await room?.dispose();
  }

  @visibleForTesting
  void onEvent(RoomEvent event) {
    switch (event) {
      case DataReceivedEvent():
        _onData(event);
      case TrackSubscribedEvent():
        _requested.remove(event.publication.sid);
        _refresh();
      case TrackSubscriptionExceptionEvent():
        _requested.remove(event.sid);
        _refresh();
      case ParticipantAttributesChanged():
        // 相手が翻訳を切り替えた場合も、自分の状態を合わせる
        if (event.participant.kind == ParticipantKind.AGENT &&
            event.attributes.containsKey('translation')) {
          _translate = event.attributes['translation'] != 'off';
        }
        _refresh();
      case TrackMutedEvent(participant: LocalParticipant(), publication: final publication)
          when publication.source == TrackSource.microphone:
        // サーバー側からマイクを止められた場合も反映する
        _muted = true;
        _refresh();
      case RoomAttemptReconnectEvent() || RoomResumingEvent():
        // スマートフォンが圏外だと、部品はResumingも出さずに、電波が戻るのを待つ
        _onCutOff();
      case RoomReconnectingEvent():
        // 同じ接続には戻れず、部品が入り直そうとしている。任せると、マイクを送り直せなくても知らせが来ず、
        // アプリも同時に入り直して、マイクを取り合うことがある。入り直すのは、いつもアプリにする
        unawaited(_onDisconnected(null, retrySeconds: [0, ..._retrySeconds]));
      case RoomReconnectedEvent():
        _requested.clear();
        _phase = CallPhase.waiting;
        _tellHold(); // 切れている間に変わったことが、届いていないかもしれない
        _onBack();
        _refresh();
      case ParticipantConnectedEvent(:final participant):
        _release(participant.identity);
        _gone.remove(participant.identity)?.cancel();
        _refresh();
      case ParticipantDisconnectedEvent(:final participant):
        final peer = participant.identity;
        if (_held.containsKey(peer)) {
          _hold(peer, _returnPatience);
        } else if (_isLost(participant) && participant.kind == ParticipantKind.STANDARD) {
          _gone[peer]?.cancel();
          _gone[peer] = Timer(_returnPatience, () {
            _gone.remove(peer);
            _refresh();
          });
        }
        _refresh();
      case RoomDisconnectedEvent():
        unawaited(_onDisconnected(event.reason));
      default:
        _refresh();
    }
  }

  Future<void> _onDisconnected(
    DisconnectReason? reason, {
    List<int> retrySeconds = _retrySeconds,
  }) async {
    final room = _room, events = _events;
    if (room == null || _phase == CallPhase.ended) return;
    _room = null;
    _events = null;
    _requested.clear();
    _stopAllTails();
    switch (reason) {
      case DisconnectReason.roomDeleted || DisconnectReason.roomClosed:
        await _closeRoom(room, events);
        return _finish(EndReason.broadcastEnded);
      case DisconnectReason.participantRemoved:
        // 通信が切れていた間に、ほかの支援者が入った
        await _closeRoom(room, events);
        return _finish(EndReason.busy);
      case DisconnectReason.duplicateIdentity:
        await _closeRoom(room, events);
        return _finish(EndReason.openedElsewhere);
      default:
    }
    unawaited(link.check());
    _onCutOff();
    final turn = ++_rejoins;
    await _closeRoom(room, events);
    await _keepMicrophone();
    for (final seconds in retrySeconds) {
      await Future.any([Future<void>.delayed(Duration(seconds: seconds)), link.nextOnline]);
      // 圏外の間に試すと、戻った後も、届かない返事を待ち続けることがある
      while (link.offline && isCutOff) {
        await Future.any([link.nextOnline, closed]);
      }
      if (!isCutOff || turn != _rejoins) return;
      try {
        return await _connect();
      } on ApiException catch (error) {
        final reason = _reasonFor(error);
        if (reason != null) return _finish(reason);
      } on Object catch (error) {
        debugPrint('could not reconnect: $error');
      }
      if (turn != _rejoins) return; // 入る途中でまた切れて、別の回が入り直している
    }
    await _finish(EndReason.connectionLost);
  }

  Future<void> _keepMicrophone() async {
    if (_microphone != null) await devices.microphone.keepOn();
    if (_microphone == null) await devices.microphone.close(); // その間に通話が終わった
  }

  /// つなぎ直しても直らないエラーなら、終了の理由を返す。
  static EndReason? _reasonFor(ApiException error) => switch (error.code) {
    'broadcast_ended' => EndReason.broadcastEnded,
    'broadcast_busy' => EndReason.busy,
    'translation_full' => EndReason.translationFull,
    'sign_in_required' => EndReason.signInRequired,
    'recording_unavailable' => EndReason.recordingUnavailable,
    _ => null,
  };

  Future<void> _finish(EndReason reason) async {
    if (_phase == CallPhase.ended) return;
    _endReason = reason;
    _setPhase(CallPhase.ended);
    final room = _room, events = _events;
    _room = null;
    _events = null;
    _stopAllTails();
    _recordingCheck?.cancel();
    _notice?.cancel();
    _giveUp?.cancel();
    _alert?.cancel();
    _videoWatch?.cancel();
    for (final timer in _gone.values) {
      timer.cancel();
    }
    _gone.clear();
    _holdReminder?.cancel();
    _holdReminder = null;
    _held.keys.toList().forEach(_release);
    _asked?.cancel();
    if (reason == EndReason.hungUp) _reportEnd();
    try {
      await _closeRoom(room, events);
      await _closeDevices();
    } finally {
      _closed.complete();
    }
  }

  void _reportEnd() {
    final id = _broadcastId;
    if (id == null) return;
    // 届かなくても、サーバーが切断を検知して片付ける
    unawaited(
      (isBroadcaster ? api.end(id) : api.leave(id)).catchError(
        (Object error) => debugPrint('could not report the end: $error'),
      ),
    );
  }

  Future<void> _closeDevices() async {
    await _speakerChanges?.cancel();
    await _cameraStates?.cancel();
    await _switching; // 切り替えの後に開いたカメラも止める
    final camera = _camera, microphone = _microphone;
    _camera = null;
    _microphone = null;
    await camera?.stop();
    await camera?.dispose();
    await microphone?.stop();
    await microphone?.dispose();
    await devices.microphone.close();
    await devices.speaker.dispose();
  }

  // ---- 字幕と翻訳音声 ----

  void _onData(DataReceivedEvent event) {
    if (event.topic == 'hold') return _onPeerHold(event);
    // サーバーからの通知には、送り主のIDが付かない
    if (event.topic == 'assist' && event.participantIdentity.isEmpty && isBroadcaster) {
      _asked?.cancel();
      _asked = Timer(_askedTime, () {
        _asked = null;
        _notify();
      });
      return _notify();
    }
    // 字幕と再生の通知は、翻訳エージェントからのものだけを信用する
    if (event.participantIdentity != _interpreter?.identity) return;
    switch (event.topic) {
      case 'caption':
        final caption = Caption.parse(event.data);
        if (caption == null || !captions.add(caption)) return;
        _showOnDisplays(caption);
        if (caption.speaker == me) _setNotice(caption.missed);
        _notify();
      case 'missed_caption':
        final caption = Caption.parse(event.data);
        if (caption != null && captions.add(caption, late: true)) _notify();
      case 'unheard':
        if (_message(event.data)?['speaker'] != me) return;
        _setNotice(true);
        _notify();
      case 'voice':
        if (_message(event.data)
            case {
              'speaker': final String speaker,
              'language': final String heard,
              'playing': final bool playing,
            }
            when heard == language && speaker != me) {
          _setPlaying(speaker, playing);
        }
    }
  }

  /// 通知の中身。版の違うサーバーから届いた、解釈できないものはnull。
  static Map<String, dynamic>? _message(List<int> data) {
    try {
      return jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
    } on Object {
      return null;
    }
  }

  void _onPeerHold(DataReceivedEvent event) {
    final peer = event.participantIdentity;
    if (!peers.any((p) => p.identity == peer)) return;
    if (utf8.decode(event.data, allowMalformed: true) == 'on') {
      _hold(peer, _holdPatience);
    } else {
      _release(peer);
    }
    _refresh();
  }

  void _hold(String peer, Duration patience) {
    _release(peer);
    _held[peer] = Timer(patience, () {
      _held.remove(peer);
      _refresh();
    });
  }

  void _release(String peer) => _held.remove(peer)?.cancel();

  void _showOnDisplays(Caption caption) {
    if (caption.speaker == me || caption.translation.isEmpty) return;
    for (final display in devices.displays) {
      final lines = compactLines(caption, display.capabilities);
      if (lines == null) continue;
      // 外部機器が外れても通話は続け、字幕はスマートフォンの画面で読める
      unawaited(
        display.show(lines).catchError((Object error) => debugPrint('display failed: $error')),
      );
    }
  }

  void _setNotice(bool shown) {
    _notice?.cancel();
    _notice = shown
        ? Timer(_noticeTime, () {
            _notice = null;
            _notify();
          })
        : null;
  }

  void _setPlaying(String speaker, bool playing) {
    _tails.remove(speaker)?.cancel();
    if (playing) {
      if (_playing.isEmpty) _talkingOver = _room?.localParticipant?.isSpeaking ?? false;
      _playing.add(speaker);
      _refresh();
    } else {
      _tails[speaker] = Timer(_playbackTail, () {
        _tails.remove(speaker);
        _playing.remove(speaker);
        _refresh();
      });
    }
  }

  void _stopAllTails() {
    for (final timer in _tails.values) {
      timer.cancel();
    }
    _tails.clear();
    _playing.clear();
  }

  // ---- 状態の反映 ----

  void _refresh() {
    final room = _room;
    if (room == null || _phase == CallPhase.ended) return _notify();
    for (final peer in peers) {
      _names[peer.identity] = peer.name;
    }
    if (_phase == CallPhase.waiting || _phase == CallPhase.talking) {
      _phase = peers.isEmpty ? CallPhase.waiting : CallPhase.talking;
    }
    if (peers.isEmpty) {
      _talkingSince = null;
      _recordingCheck?.cancel();
    } else if (_talkingSince == null) {
      _talkingSince = DateTime.now();
      _talked = true;
      if (_retention.recording) _recordingCheck = Timer(_recordingPatience, _notify);
    }
    _syncTracks(room);
    _applyMic(room);
    _watchVideo();
    _notify();
  }

  /// 映像のデータが届いているかを、続けて確かめる。
  ///
  /// 相手の回線が弱いと、通話はつながったまま、映像だけが止まる。画面には直前の映像が残り、
  /// いまの様子だと思わせてしまう。
  void _watchVideo() {
    if (isBroadcaster || _videoWatch != null) return;
    _videoWatch = Timer.periodic(_videoInterval, (_) => _checkVideo());
  }

  Future<void> _checkVideo() async {
    final track = remoteVideo, before = _frames, wasFrozen = isVideoFrozen;
    num? frames;
    try {
      if (track is RemoteVideoTrack) frames = (await track.getReceiverStats())?.framesDecoded;
    } on Object catch (error) {
      debugPrint('could not check the video: $error');
    }
    if (_disposed || _phase == CallPhase.ended) return;
    // アプリが見えない間は、映像を受け取るのを自分から休んでいる
    final visible = switch (WidgetsBinding.instance.lifecycleState) {
      null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
      _ => false,
    };
    _frames = frames;
    _videoStops = visible && frames != null && frames == before ? _videoStops + 1 : 0;
    if (isVideoFrozen != wasFrozen) _notify();
  }

  /// 声が届かないことと、また届くようになったことを、合図でも知らせる。
  void _updateAlert() {
    final cut = _phase != CallPhase.ended && (isCutOff || isPeerLost);
    if (cut) {
      _ownLoss = isCutOff;
      _alert ??= Timer(_alertDelay, () {
        _alerted = true;
        devices.alerts.lost();
      });
    } else if (_alert != null) {
      _alert!.cancel();
      _alert = null;
      // 相手が戻らずに、待つのをやめたときは鳴らさない
      final back = _phase == CallPhase.talking || (_ownLoss && _phase == CallPhase.waiting);
      if (_alerted && back) devices.alerts.back();
      _alerted = false;
    }
  }

  void _syncTracks(Room room) {
    final publications = {
      for (final p in room.remoteParticipants.values)
        for (final t in p.trackPublications.values) t.sid: (participant: p, publication: t),
    };
    final tracks = [
      for (final (:participant, :publication) in publications.values)
        if (participant.kind == ParticipantKind.AGENT)
          ?PeerTrack.translation(publication.sid, publication.name)
        else if (publication.source == TrackSource.camera)
          PeerTrack(sid: publication.sid, role: TrackRole.camera, speaker: participant.identity)
        else if (publication.source == TrackSource.microphone)
          PeerTrack(
            sid: publication.sid,
            role: TrackRole.microphone,
            speaker: participant.identity,
          ),
    ];
    _playable = tracksToPlay(me: me, language: language, translate: _translate, tracks: tracks);
    for (final (participant: _, :publication) in publications.values) {
      final play = _playable.contains(publication.sid);
      final original = tracks.any(
        (t) => t.sid == publication.sid && t.role == TrackRole.microphone,
      );
      if (play || original) {
        if (!publication.subscribed && _requested.add(publication.sid)) {
          unawaited(publication.subscribe());
        }
        // 訳を聞いている間も、原音は送信だけ止めて受信を続ける。相手がマイクを切ったことが分かり、
        // 訳が止まったときもすぐ原音に戻せる
        if (original) unawaited(play ? publication.enable() : publication.disable());
      } else if (publication.subscribed) {
        _requested.remove(publication.sid);
        unawaited(publication.unsubscribe());
      }
    }
    // 翻訳が止まってトラックがなくなったら、再生も終わったとみなす
    _playing.removeWhere(
      (speaker) => !tracks.any((t) => t.role == TrackRole.translation && t.speaker == speaker),
    );
  }

  void _applyMic(Room room) {
    if (_playing.isEmpty) _talkingOver = _interrupted = false;
    // 音を無音にするだけで、送信は続ける。相手の画面の表示は変わらず、翻訳も発言の終わりを検知できる
    _microphone?.mediaStreamTrack.enabled = mic == MicState.open;
    // 話している間は、スピーカーの音をマイクに入れない。電話の間は、電話の相手に聞こえないようにする
    final quiet =
        isOnHold || _interrupted || (pushToTalk && _pressed && devices.speaker.reachesMicrophone);
    for (final participant in room.remoteParticipants.values) {
      for (final publication in participant.audioTrackPublications) {
        publication.track?.mediaStreamTrack.enabled = !quiet && _playable.contains(publication.sid);
      }
    }
  }

  void _setPhase(CallPhase phase) {
    if (_phase == CallPhase.ended) return;
    _phase = phase;
    _notify();
  }

  void _notify() {
    if (_disposed) return;
    _updateAlert();
    notifyListeners();
  }
}
