import 'dart:async';
import 'dart:io' show Directory, File;

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show NativeAudioManagement;
import 'package:livekit_client/livekit_client.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:video_player/video_player.dart';

import 'devices.dart';
import 'phone.dart';

/// スマートフォンのマイクで、声の質問を聞き取る。通話と同じ部品で、周りの雑音を減らす。
class PhoneVoiceInput implements VoiceInput {
  LocalAudioTrack? _track;

  /// 最初の音が届いたか、その前にやめた。
  Completer<void>? _arrived;
  CancelListenFunc? _stopListening;

  @override
  Future<void> open(void Function(Uint8List pcm) onSound) async {
    // ブラウザとiPhoneは、マイクを開くときに自分で確認を出す
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      if (!await Permission.microphone.request().isGranted) throw StateError('the mic is denied');
    }
    await untilPromptCanShow();
    await close();
    final arrived = _arrived = Completer<void>();
    arrived.future.ignore();
    final track = await LocalAudioTrack.create(
      const AudioCaptureOptions(
        echoCancellation: true,
        noiseSuppression: true,
        autoGainControl: true,
      ),
    );
    if (arrived.isCompleted) {
      // 待つ間に、やめたか、開き直した。後から開いたほうには触れない
      await track.stop();
      await track.dispose();
      return await arrived.future;
    }
    _track = track;
    try {
      _stopListening = track.addAudioRenderer(
        options: const AudioRendererOptions(sampleRate: voiceRate),
        onFrame: (frame) {
          if (!arrived.isCompleted) {
            frame.sampleRate == voiceRate
                ? arrived.complete()
                : arrived.completeError(StateError('the mic gave ${frame.sampleRate} Hz'));
          }
          onSound(frame.data);
        },
      );
      await track.start();
      // 音が届き始める前に「話してください」と出すと、出だしが抜ける
      await arrived.future.timeout(const Duration(seconds: 10));
    } on Object {
      if (_track == track) await close();
      rethrow;
    }
  }

  @override
  Future<void> close() async {
    final track = _track, stopListening = _stopListening, arrived = _arrived;
    if (arrived != null && !arrived.isCompleted) arrived.completeError(StateError('canceled'));
    _track = null;
    _stopListening = null;
    await stopListening?.call();
    if (track == null) return;
    await track.stop();
    // 通話につながない音は、映像と違い、止めてもOSのマイクが開いたままになる
    if (!kIsWeb) await NativeAudioManagement.stopLocalRecording();
    await track.dispose();
  }
}

/// スマートフォンのスピーカーかイヤホンで、読み上げを鳴らす。
class PhoneVoiceOutput implements VoiceOutput {
  Completer<void>? _ended;
  late final Future<Directory> _folder = _emptyFolder();

  @override
  Future<void> play(Uint8List sound) async {
    await stop();
    final ended = _ended = Completer<void>();
    ended.future.ignore(); // 開けなかったときは、initialize も同じ失敗を知らせる
    final wav = sound.length > 4 && String.fromCharCodes(sound, 0, 4) == 'RIFF';
    File? file;
    final VideoPlayerController player;
    if (kIsWeb) {
      player = VideoPlayerController.networkUrl(
        Uri.dataFromBytes(sound, mimeType: wav ? 'audio/wav' : 'audio/mpeg'),
      );
    } else {
      // iPhoneの再生の部品は、ファイルしか受け取れない。鳴り終わったら消す
      final folder = await _folder;
      file = File('${folder.path}/${identityHashCode(ended)}.${wav ? 'wav' : 'mp3'}');
      await file.writeAsBytes(sound);
      player = VideoPlayerController.file(file);
    }
    try {
      player.addListener(() {
        if (ended.isCompleted) return;
        if (player.value.hasError) {
          ended.completeError(StateError('could not play: ${player.value.errorDescription}'));
        } else if (player.value.isCompleted) {
          ended.complete();
        }
      });
      await player.initialize();
      if (ended.isCompleted) return await ended.future;
      await player.play();
      await ended.future;
    } finally {
      await player.dispose();
      await file?.delete();
    }
  }

  @override
  Future<void> stop() async {
    final ended = _ended;
    _ended = null;
    if (ended != null && !ended.isCompleted) ended.complete();
  }

  /// 声を置く場所。鳴らしている間にアプリが終わって、残っていたものは、ここで消す。
  static Future<Directory> _emptyFolder() async {
    final folder = Directory('${(await getTemporaryDirectory()).path}/answers');
    if (await folder.exists()) await folder.delete(recursive: true);
    return folder.create();
  }
}
