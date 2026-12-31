import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show EventChannel;
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_webrtc/flutter_webrtc.dart' show NativeAudioManagement;
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';

import '../call/still.dart';
import 'devices.dart';

/// スマートフォン本体のカメラ。
class PhoneCamera implements VideoInput {
  PhoneCamera({this._size = VideoParametersPresets.h720_169});

  final VideoParameters _size;
  CameraPosition _position = CameraPosition.back;
  LocalVideoTrack? _track;

  @override
  bool get canSwitch => true;

  CameraPosition get position => _position;

  @override
  Future<LocalVideoTrack> open() async => _track = await LocalVideoTrack.createCameraTrack(
    CameraCaptureOptions(cameraPosition: _position, params: _size),
  );

  @override
  Future<LocalVideoTrack> switchCamera() async {
    final track = _track!, before = _position;
    final next = before == CameraPosition.back ? CameraPosition.front : CameraPosition.back;
    if (track.sender != null) {
      await track.setCameraPosition(next);
      _position = next;
      return track;
    }
    // livekit_clientは、送り始める前の映像を切り替えられないので、開き直す
    await track.stop();
    _position = next;
    try {
      return await open();
    } on Object catch (error) {
      debugPrint('could not open the other camera: $error');
      _position = before;
      return open();
    }
  }

  /// 調べられるのは、Android 10以降。iPhoneは、カメラが空くとOSが撮影を再開する。
  @override
  Stream<CameraState> get states => !kIsWeb && defaultTargetPlatform == TargetPlatform.android
      ? const EventChannel('remote_assist/camera')
            .receiveBroadcastStream()
            .map((name) => CameraState.values.byName(name as String))
      : const Stream.empty();

  @override
  Future<LocalVideoTrack> reopen() async {
    final track = _track!;
    if (track.sender != null) {
      await track.restartTrack();
      return track;
    }
    await track.stop();
    return open();
  }
}

/// スマートフォン本体のカメラで、写真を1枚撮る。
class PhonePhoto implements PhotoInput {
  /// 一部だけを広げて送っても文字が読めるよう、通話の映像より細かくする。
  final _camera = PhoneCamera(size: VideoParametersPresets.h1080_169);
  LocalVideoTrack? _track;
  Future<void> _last = Future.value();

  @override
  bool get canSwitch => _camera.canSwitch;

  /// 頼まれた順に、1つずつ行う。開く途中や切り替える途中で閉じても、カメラを開いたままにしない。
  Future<T> _inOrder<T>(Future<T> Function() work) {
    final done = _last.then((_) => work());
    _last = done.then((_) {}, onError: (_) {});
    return done;
  }

  @override
  Future<VideoTrack?> open() => _inOrder(() async {
    // ブラウザとiPhoneは、カメラを開くときに自分で確認を出す
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      if (!await askPermission(Permission.camera)) throw StateError('the camera is denied');
    }
    await _release();
    return _track = await _camera.open();
  });

  @override
  Future<VideoTrack?> switchCamera() => _inOrder(() async {
    final before = _track;
    if (before == null) throw StateError('the camera is closed');
    final after = _track = await _camera.switchCamera();
    if (after != before) await before.dispose();
    return after;
  });

  @override
  Future<ui.Image> take() => captureStill(_track!);

  @override
  Future<void> close() => _inOrder(_release);

  Future<void> _release() async {
    final track = _track;
    _track = null;
    await track?.stop();
    await track?.dispose();
  }
}

/// スマートフォンのマイク。イヤホンをつなぐと、OSがそちらのマイクに切り替える。
class PhoneMicrophone implements AudioInput {
  @override
  Future<LocalAudioTrack> open() async {
    await untilPromptCanShow();
    final track = await LocalAudioTrack.create(
      const AudioCaptureOptions(
        echoCancellation: true,
        noiseSuppression: true,
        autoGainControl: true,
      ),
    );
    // livekit_clientは、送る準備ができる前に録音を始めておく。AndroidのWebRTC（m150）は、録音中に
    // 送る準備をすると、まれにアプリごと異常終了する。先に始めて止めておくと、準備の後に録音が始まる
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      await track.start();
      await NativeAudioManagement.stopLocalRecording();
    }
    return track;
  }

  static bool get _isPhone => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// iPhoneでは、録音を止めると、画面を消している間にアプリごと止められ、入り直せなくなる。
  /// 入り直した後も、再生が先に始まってから録音を足すことになり、マイクの音が入らないことがある。
  @override
  Future<void> keepOn() => _record(NativeAudioManagement.startLocalRecording);

  @override
  Future<void> close() => _record(NativeAudioManagement.stopLocalRecording);

  Future<void> _record(Future<void> Function() change) async {
    if (!_isPhone) return;
    try {
      await change();
    } on Object catch (error) {
      debugPrint('could not change the recording: $error'); // 電話に出ている間など
    }
  }
}

/// スマートフォンのスピーカー。イヤホンをつなぐと、OSがそちらに切り替える。
class PhoneSpeaker implements AudioOutput {
  final _changes = StreamController<void>.broadcast();
  StreamSubscription<List<MediaDevice>>? _subscription;
  bool _headset = false;

  @override
  bool get reachesMicrophone => !_headset;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<void> start() async {
    if (_changes.isClosed) return;
    _subscription ??= Hardware.instance.onDeviceChange.stream.listen(_update);
    _update(await Hardware.instance.enumerateDevices());
  }

  void _update(List<MediaDevice> devices) {
    if (_changes.isClosed) return; // 調べている間に、通話が終わった
    final headset = playsOnHeadset(devices);
    if (headset == _headset) return;
    _headset = headset;
    _changes.add(null);
  }

  @override
  Future<void> dispose() async {
    await _subscription?.cancel();
    await _changes.close();
  }
}

/// いまの再生先がイヤホンやヘッドセットか。
bool playsOnHeadset(List<MediaDevice> devices) {
  final outputs = devices.where((d) => d.kind == 'audiooutput');
  // ブラウザは、つながっている機器をすべて挙げ、使っているものを「default」で示す
  final current = outputs.where((d) => d.deviceId == 'default');
  return (current.isEmpty ? outputs : current).any(isHeadset);
}

/// OSが伝える名前から、イヤホンやヘッドセットかを判断する。名前は、OSの表示言語で伝えられる。
///
/// 車載機器や外付けスピーカーも「Bluetooth」と表示されることがある。
bool isHeadset(MediaDevice device) {
  // 「スピーカー/ヘッドホン」という名前では、どちらから鳴っているか分からない
  if (RegExp(r'speaker|スピーカー|扬声器|揚聲器', caseSensitive: false).hasMatch(device.label)) return false;
  return RegExp(
    r'head(phone|set)|ear(bud|phone|pod)|airpods|bluetooth|'
    r'ヘッド(ホン|フォン|セット)|イヤ(ホン|フォン)|耳机|耳機|耳麦',
    caseSensitive: false,
  ).hasMatch('${device.deviceId} ${device.groupId} ${device.label}');
}

/// iPhoneで、使用許可の確認を出せるようになるのを待つ。
///
/// カメラの確認に答えた直後は、その窓がまだ閉じきっていない。続けてマイクを開くと、
/// livekit_clientは確認を出さずに「許可されていない」と返す。
Future<void> untilPromptCanShow({Duration patience = const Duration(seconds: 5)}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  final state = WidgetsBinding.instance.lifecycleState;
  if (state == null || state == AppLifecycleState.resumed) return;
  final shown = Completer<void>();
  final listener = AppLifecycleListener(onResume: shown.complete);
  await shown.future.timeout(patience, onTimeout: () {});
  listener.dispose();
}

final _asking = <Permission, Future<bool>>{};

/// カメラかマイクの使用許可を、1つだけ求める。
///
/// 確認の窓が出ている間にまた求めると、部品は失敗を返す。アプリを離れて戻ったときに起きるので、
/// 許可済みなら求めず、答えを待っている間なら同じ答えを待つ。
Future<bool> askPermission(Permission permission) async {
  if (await permission.isGranted) return true;
  return _asking[permission] ??= permission.request().isGranted.whenComplete(() {
    _asking.remove(permission);
  });
}

/// カメラとマイクの使用許可を求める。
///
/// Bluetoothはイヤホンを使うため、通知は通話中であることを示すためのもので、許可されなくても通話はできる。
Future<bool> requestPhonePermissions({required bool camera}) async {
  // ブラウザとiPhoneは、カメラやマイクを開くときに自分で確認を出す。iPhoneで先に求めると、
  // Xcodeから直接ビルドしたときに、確認を出さずに「許可されていない」と返ることがある
  if (kIsWeb || defaultTargetPlatform == TargetPlatform.iOS) return true;
  final needed = [if (camera) Permission.camera, Permission.microphone];
  final results = await [
    ...needed,
    if (defaultTargetPlatform == TargetPlatform.android) ...[
      Permission.bluetoothConnect,
      Permission.notification,
    ],
  ].request();
  return needed.every((p) => results[p]?.isGranted ?? false);
}
