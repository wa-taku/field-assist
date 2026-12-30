/// 映像と音声の入り口・出口、文字の表示先。
///
/// 通話の処理はここにある部品だけを使い、相手がスマートフォン本体かスマートグラスかを知らない。
/// 外部機器に対応するときは、機器ごとの実装を追加して [CallDevices] に渡す。
library;

import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:livekit_client/livekit_client.dart';

enum CameraState {
  /// 撮影が続いている。
  on,

  /// ほかのアプリなどに使われていて、撮影できない。
  taken,

  /// 撮影は止まったが、開き直せる。
  free,
}

abstract interface class VideoInput {
  Future<LocalVideoTrack> open();

  /// 前後のカメラなど、切り替えられる映像があるか。
  bool get canSwitch;

  /// 切り替えて、その後の映像を返す。まだ送っていない映像は、新しいものに替わることがある。
  /// 替わったときは、前の映像を止めてある。
  Future<LocalVideoTrack> switchCamera();

  /// 撮影が続いているかを、定期的に知らせる。調べられない機器では、何も届かない。
  Stream<CameraState> get states;

  /// 止まった映像を、同じカメラで開き直す。返すものは [switchCamera] と同じ。
  Future<LocalVideoTrack> reopen();
}

/// 写真を1枚撮る入り口。通話をせずにAIに聞くときに使う。
///
/// 映像を送り続けられず、写真だけを撮れる機器もあるので、[VideoInput] とは分けておく。
abstract interface class PhotoInput {
  /// カメラを開き、写っているものを見せる映像を返す。見せられない機器ではnull。
  /// 使用許可が要る機器では、先に求める。
  Future<VideoTrack?> open();

  /// 前後のカメラなど、切り替えられるカメラがあるか。
  bool get canSwitch;

  /// 切り替えて、その後の映像を返す。
  Future<VideoTrack?> switchCamera();

  Future<ui.Image> take();
  Future<void> close();
}

abstract interface class AudioInput {
  Future<LocalAudioTrack> open();

  /// 通話の接続を閉じると録音も止まる端末で、入り直すまで録音を続ける。
  Future<void> keepOn();

  /// 開いたものを止めた後に呼ぶ。[keepOn] で続けた録音も止める。
  Future<void> close();
}

abstract interface class AudioOutput {
  /// 再生した音をマイクが拾うおそれがあるか。イヤホンならfalse。
  bool get reachesMicrophone;

  /// つなぎ替えなどで [reachesMicrophone] が変わったことを知らせる。
  Stream<void> get changes;

  Future<void> start();
  Future<void> dispose();
}

/// 声の質問を録る音。16ビット、1チャンネル。サーバーと同じ値にする。
const voiceRate = 16000;
const voiceLimit = Duration(seconds: 30);

/// 声の質問を聞き取るマイク。通話をせずにAIに聞くときに使う。
abstract interface class VoiceInput {
  /// マイクを開き、届いた音を [onSound] に [voiceRate] のPCMで渡し続ける。
  /// 実際に音が届き始めてから終わる。使用許可が要る機器では、先に求める。
  Future<void> open(void Function(Uint8List pcm) onSound);

  /// マイクを放す。開いていなければ何もしない。開くのを待っている途中なら、やめる。
  Future<void> close();
}

/// 音の大きさ。普通の話し声で半分くらいになるよう、-60〜0dBを0〜1にする。
double loudness(Uint8List pcm) {
  final data = ByteData.sublistView(pcm);
  var sum = 0.0;
  for (var i = 0; i + 1 < pcm.length; i += 2) {
    final sample = data.getInt16(i, Endian.little) / 32768;
    sum += sample * sample;
  }
  if (sum == 0) return 0;
  return (1 + 10 * log(sum / (pcm.length ~/ 2)) / ln10 / 60).clamp(0, 1);
}

/// 答えの読み上げを鳴らす出口。
abstract interface class VoiceOutput {
  /// WAVかMP3を1つ鳴らし、鳴り終わるか [stop] されるまで待つ。
  Future<void> play(Uint8List sound);
  Future<void> stop();
}

/// 表示先が対応している範囲。文字の形は機器に内蔵されたものを使うため、
/// アプリは文字データだけを送り、対応していない言語は送らない。
class DisplayCapabilities {
  const DisplayCapabilities({required this.languages, required this.columns, required this.lines});

  final Set<String> languages;

  /// 1行に入る半角文字の数。漢字やかなは2文字分として数える。
  final int columns;
  final int lines;
}

/// 外部の小さな表示先。スマートフォンの画面には、いつも全文を出す。
abstract interface class CaptionDisplay {
  DisplayCapabilities get capabilities;
  Future<void> show(List<String> lines);
}

/// 画面を見ていなくても、通信の切れ目に気づけるようにする合図。
abstract interface class Alerts {
  /// 通信が切れて、声が届かない。
  void lost();

  /// 通信が戻った。
  void back();
}

class CallDevices {
  const CallDevices({
    required this.camera,
    required this.microphone,
    required this.speaker,
    required this.alerts,
    this.displays = const [],
  });

  final VideoInput camera;
  final AudioInput microphone;
  final AudioOutput speaker;
  final Alerts alerts;
  final List<CaptionDisplay> displays;
}
