import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../devices/devices.dart';

/// 答えの声を、届いた順に鳴らす。
class AnswerReader extends ChangeNotifier {
  AnswerReader(this._output) {
    _lifecycle = AppLifecycleListener(onHide: stop); // 離れている間は、鳴らさない
  }

  final VoiceOutput _output;
  late final AppLifecycleListener _lifecycle;
  final List<Uint8List> _sounds = [];
  int _next = 0;
  bool _reading = false, _failed = false, _disposed = false;

  /// 途中で止められた。この答えの続きが届いても、鳴らさない。
  bool _hushed = false;

  /// 止めるたびに変わる。止めた後に、前の続きが鳴らないようにする。
  int _turn = 0;

  bool get hasSound => _sounds.isNotEmpty;
  bool get reading => _reading;

  /// 声を作れなかったか、鳴らせなかった。
  bool get failed => _failed;

  /// 次の1文を足す。[play] でなければ、後で [replay] したときだけ鳴る。
  void add(Uint8List sound, {required bool play}) {
    _sounds.add(sound);
    if (!play || _hushed) {
      _next = _sounds.length;
    } else if (!_reading) {
      unawaited(_read());
    }
    _notify();
  }

  void replay() {
    stop();
    _hushed = false;
    _next = 0;
    unawaited(_read());
  }

  void stop() {
    _turn++;
    _hushed = true;
    _next = _sounds.length;
    _reading = false;
    unawaited(_output.stop());
    _notify();
  }

  /// 次の質問のために、前の答えの声を捨てる。
  void clear() {
    stop();
    _sounds.clear();
    _next = 0;
    _failed = _hushed = false;
    _notify();
  }

  void fail() {
    _failed = true;
    _notify();
  }

  Future<void> _read() async {
    final turn = _turn;
    _reading = true;
    _notify();
    try {
      while (turn == _turn && _next < _sounds.length) {
        await _output.play(_sounds[_next++]);
      }
    } on Object catch (error) {
      debugPrint('could not read the answer aloud: $error');
      if (turn == _turn) _failed = true;
    }
    if (turn != _turn) return;
    _reading = false;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _lifecycle.dispose();
    stop();
    super.dispose();
  }
}
