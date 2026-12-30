import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

/// 音に人の声が入っているかを見分けるモデル（Silero VAD 6.3）。
///
/// 端末の中だけで計算するので、話しかけられるまで、音をどこにも送らずに待てる。
/// 小さなモデルなので、機種ごとの部品を足さず、Dartで計算する（ブラウザでも同じものが動く）。
/// 計算の順序は、配布元の silero_vad/tinygrad_model.py と同じ。
class SileroVad {
  /// [weights] は、tool/silero_vad.py が作るファイル。
  factory SileroVad(ByteData weights) {
    final read = _Reader(weights);
    return SileroVad._(
      [
        _Conv(read, from: _bins, to: 128),
        _Conv(read, from: 128, to: 64, stride: 2),
        _Conv(read, from: 64, to: 64, stride: 2),
        _Conv(read, from: 64, to: _state),
      ],
      _Lstm(read),
      read(_state),
      read(1).single,
    );
  }

  SileroVad._(this._convs, this._lstm, this._weight, this._bias);

  static Future<SileroVad> load() async =>
      SileroVad(await rootBundle.load('assets/silero_vad.bin'));

  /// 1回に渡す音の数。16kHzで32ミリ秒。
  static const window = 512;

  static const _before = 64, _after = 64; // 前の音の続きと、折り返して足す分
  static const _fft = 256, _hop = 128, _bins = _fft ~/ 2 + 1, _state = 128;
  static const _times = (_before + window + _after - _fft) ~/ _hop + 1;

  final List<_Conv> _convs;
  final _Lstm _lstm;
  final Float32List _weight;
  final double _bias;
  final _input = Float32List(_before + window + _after);
  static final _basis = _waves();

  /// 続けて渡した、次の [window] 個の音（-1〜1）に、声が入っている確からしさ（0〜1）。
  double call(Float32List samples) {
    _input.setRange(0, _before, _input, window); // 前の回の終わり
    _input.setRange(_before, _before + window, samples);
    const end = _before + window;
    for (var i = 0; i < _after; i++) {
      _input[end + i] = _input[end - 2 - i];
    }
    var x = _spectrum();
    for (final conv in _convs) {
      x = conv(x);
    }
    final h = _lstm(x);
    var sum = _bias;
    for (var i = 0; i < _state; i++) {
      if (h[i] > 0) sum += _weight[i] * h[i];
    }
    return 1 / (1 + exp(-sum));
  }

  /// 前の音を忘れる。マイクを開き直したときに使う。
  void reset() {
    _input.fillRange(0, _input.length, 0);
    _lstm.reset();
  }

  /// 時刻ごとの、周波数の強さ。
  Float32List _spectrum() {
    final out = Float32List(_times * _bins);
    for (var t = 0; t < _times; t++) {
      for (var bin = 0; bin < _bins; bin++) {
        var re = 0.0, im = 0.0;
        final at = bin * _fft * 2;
        for (var i = 0; i < _fft; i++) {
          final sample = _input[t * _hop + i];
          re += sample * _basis[at + i];
          im += sample * _basis[at + _fft + i];
        }
        out[t * _bins + bin] = sqrt(re * re + im * im);
      }
    }
    return out;
  }

  static Float32List _waves() {
    final out = Float32List(_bins * _fft * 2);
    for (var bin = 0; bin < _bins; bin++) {
      for (var i = 0; i < _fft; i++) {
        final hann = .5 - .5 * cos(2 * pi * i / _fft), angle = 2 * pi * bin * i / _fft;
        out[bin * _fft * 2 + i] = hann * cos(angle);
        out[bin * _fft * 2 + _fft + i] = -hann * sin(angle);
      }
    }
    return out;
  }
}

class _Reader {
  _Reader(this._data);

  final ByteData _data;
  int _at = 0;

  Float32List call(int count) {
    final out = Float32List(count);
    for (var i = 0; i < count; i++, _at += 4) {
      out[i] = _data.getFloat32(_at, Endian.little);
    }
    return out;
  }
}

/// 前後1つずつを合わせて見る、幅3の畳み込みと、負の値を0にする計算。値は、時刻、種類の順に並べる。
class _Conv {
  _Conv(_Reader read, {required this.from, required this.to, this.stride = 1})
    : _weight = read(to * from * 3),
      _bias = read(to);

  final int from, to, stride;
  final Float32List _weight, _bias; // [_weight] は、出力、入力、位置の順

  Float32List call(Float32List x) {
    final times = x.length ~/ from, length = (times - 1) ~/ stride + 1;
    final out = Float32List(length * to);
    for (var t = 0; t < length; t++) {
      final now = t * stride * from;
      final last = now - from, next = now + from; // はみ出した所は0とみなす
      final hasLast = last >= 0, hasNext = next < x.length;
      for (var o = 0; o < to; o++) {
        var sum = _bias[o], w = o * from * 3;
        for (var i = 0; i < from; i++, w += 3) {
          if (hasLast) sum += _weight[w] * x[last + i];
          sum += _weight[w + 1] * x[now + i];
          if (hasNext) sum += _weight[w + 2] * x[next + i];
        }
        if (sum > 0) out[t * to + o] = sum;
      }
    }
    return out;
  }
}

/// 前の音を覚えておく層。
class _Lstm {
  _Lstm(_Reader read)
    : _input = read(4 * _size * _size),
      _inputBias = read(4 * _size),
      _hidden = read(4 * _size * _size),
      _hiddenBias = read(4 * _size);

  static const _size = SileroVad._state;

  final Float32List _input, _inputBias, _hidden, _hiddenBias;
  final _h = Float32List(_size), _c = Float32List(_size), _gates = Float32List(4 * _size);

  Float32List call(Float32List x) {
    for (var o = 0; o < 4 * _size; o++) {
      var sum = _inputBias[o] + _hiddenBias[o];
      final row = o * _size;
      for (var i = 0; i < _size; i++) {
        sum += _input[row + i] * x[i] + _hidden[row + i] * _h[i];
      }
      _gates[o] = sum;
    }
    for (var i = 0; i < _size; i++) {
      final keep = _sigmoid(_gates[_size + i]), add = _sigmoid(_gates[i]);
      _c[i] = keep * _c[i] + add * _tanh(_gates[2 * _size + i]);
      _h[i] = _sigmoid(_gates[3 * _size + i]) * _tanh(_c[i]);
    }
    return _h;
  }

  void reset() {
    _h.fillRange(0, _size, 0);
    _c.fillRange(0, _size, 0);
  }

  static double _sigmoid(double x) => 1 / (1 + exp(-x));
  static double _tanh(double x) => 2 * _sigmoid(2 * x) - 1;
}

/// アプリに入れたモデルを読み込む。
Future<double Function(Float32List samples)> loadSileroVad() async => (await SileroVad.load()).call;
