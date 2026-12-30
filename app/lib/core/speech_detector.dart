import 'dart:math';
import 'dart:typed_data';

import 'silero_vad.dart';

/// マイクの音から、話し始めと話し終わりを見つける。16kHz、16ビット、1チャンネルのPCMを、続けて渡す。
class SpeechDetector {
  SpeechDetector(this._isVoice, {required this.onStart, required this.onEnd});

  /// 次の [SileroVad.window] 個の音に、声が入っている確からしさ。
  final double Function(Float32List samples) _isVoice;
  final void Function() onStart;

  /// 話し終わった。渡すのは、話し始めの少し前からの音。物音など、短すぎる音ならnull。
  final void Function(Uint8List? sound) onEnd;

  static const _windowMs = SileroVad.window * 1000 ~/ 16000;

  /// この時間、声が途切れたら、話し終わったとみなす。短いと、考えながら話す途中で送ってしまう。
  static const pause = Duration(milliseconds: 1000);

  /// 声が入っていた時間がこれより短ければ、質問とみなさない。
  static const shortest = Duration(milliseconds: 250);
  static const longest = Duration(seconds: 30);

  static const _begins = .5, _continues = .35; // 途切れたとみなすのは、始まりより低い値にする
  static const _startWindows = 3; // 続けて声だったら、話し始め
  static const _leadWindows = 500 ~/ _windowMs; // 出だしの弱い音が欠けないように、前の音も付ける
  static const _tailWindows = 320 ~/ _windowMs; // 話し終わりの後は、少しだけ残す

  final _samples = Float32List(SileroVad.window);
  Uint8List _window = Uint8List(SileroVad.window * 2);
  int _filled = 0;

  /// 話している間は最初から、待っている間は直前の [_leadWindows] だけの音。
  final _kept = <Uint8List>[];
  bool _speaking = false;
  int _voiced = 0, _run = 0, _silent = 0;

  bool get speaking => _speaking;

  void add(Uint8List pcm) {
    for (var from = 0; from < pcm.length;) {
      final to = min(pcm.length, from + _window.length - _filled);
      _window.setRange(_filled, _filled + to - from, pcm, from);
      _filled += to - from;
      from = to;
      if (_filled == _window.length) _step();
    }
  }

  void reset() {
    _filled = _voiced = _run = _silent = 0;
    _speaking = false;
    _kept.clear();
  }

  void _step() {
    final window = _window, data = ByteData.sublistView(window);
    _window = Uint8List(window.length);
    _filled = 0;
    for (var i = 0; i < _samples.length; i++) {
      _samples[i] = data.getInt16(i * 2, Endian.little) / 32768;
    }
    final voice = _isVoice(_samples);
    _kept.add(window);
    if (!_speaking) {
      _run = voice >= _begins ? _run + 1 : 0;
      if (_run == _startWindows) {
        _speaking = true;
        _voiced = _run;
        _silent = 0;
        onStart();
      } else if (_kept.length > _leadWindows + _run) {
        _kept.removeAt(0);
      }
      return;
    }
    if (voice >= _begins) _voiced++;
    _silent = voice >= _continues ? 0 : _silent + 1;
    final full = _kept.length * _windowMs >= longest.inMilliseconds;
    if (_silent * _windowMs < pause.inMilliseconds && !full) return;
    final enough = _voiced * _windowMs >= shortest.inMilliseconds;
    final int end = _kept.length - max(0, _silent - _tailWindows);
    final sound = BytesBuilder(copy: false);
    _kept.take(end).forEach(sound.add);
    reset();
    onEnd(enough ? sound.takeBytes() : null);
  }
}
