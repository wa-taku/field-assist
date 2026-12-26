import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';

import 'devices.dart';

/// スマートフォン本体のカメラ。
class PhoneCamera implements VideoInput {
  CameraPosition _position = CameraPosition.back;
  LocalVideoTrack? _track;

  @override
  bool get canSwitch => true;

  CameraPosition get position => _position;

  @override
  Future<LocalVideoTrack> open() async => _track = await LocalVideoTrack.createCameraTrack(
    CameraCaptureOptions(cameraPosition: _position, params: VideoParametersPresets.h720_169),
  );

  @override
  Future<void> switchCamera() async {
    final next = _position == CameraPosition.back ? CameraPosition.front : CameraPosition.back;
    await _track?.setCameraPosition(next);
    _position = next;
  }
}

/// スマートフォンのマイク。イヤホンをつなぐと、OSがそちらのマイクに切り替える。
class PhoneMicrophone implements AudioInput {
  @override
  Future<LocalAudioTrack> open() => LocalAudioTrack.create(
    const AudioCaptureOptions(
      echoCancellation: true,
      noiseSuppression: true,
      autoGainControl: true,
    ),
  );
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
    _subscription = Hardware.instance.onDeviceChange.stream.listen(_update);
    _update(await Hardware.instance.enumerateDevices());
  }

  void _update(List<MediaDevice> devices) {
    final headset = devices.any((d) => d.kind == 'audiooutput' && isHeadset(d));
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

/// OSが伝える名前から、イヤホンやヘッドセットかを判断する。
///
/// 車載機器や外付けスピーカーも「Bluetooth」と表示されることがある。
bool isHeadset(MediaDevice device) => RegExp(
  r'head(phone|set)|ear(bud|phone)|airpods|bluetooth',
  caseSensitive: false,
).hasMatch('${device.deviceId} ${device.groupId} ${device.label}');

/// カメラとマイクの使用許可を求める。
///
/// Bluetoothはイヤホンを使うためのもので、許可されなくても通話はできる。
Future<bool> requestPhonePermissions({required bool camera}) async {
  if (kIsWeb) return true; // ブラウザが、使うときに自分で確認する
  final needed = [if (camera) Permission.camera, Permission.microphone];
  final results = await [
    ...needed,
    if (defaultTargetPlatform == TargetPlatform.android) Permission.bluetoothConnect,
  ].request();
  return needed.every((p) => results[p]?.isGranted ?? false);
}
