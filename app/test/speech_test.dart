import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_assist/core/silero_vad.dart';
import 'package:remote_assist/core/speech_detector.dart';

/// 声のように、高さと強さが揺れる音。0.32〜1.6秒だけ鳴る。
double buzz(int i) {
  final t = i / 16000;
  if (t < .32 || t >= 1.6) return 0;
  final sway = sin(4 * pi * t), f = 130 + 30 * sway;
  var sum = 0.0;
  for (var h = 1; h < 24; h++) {
    final wave = 2 * pi * h * 130 * t;
    sum += exp(-pow((h * f - 600) / 500, 2)) * sin(wave + h * sway);
    sum += .5 * exp(-pow((h * f - 1700) / 400, 2)) * sin(wave);
  }
  return .25 * (.5 + .5 * sin(8 * pi * t)) * sum;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('声の見分けは、元のモデルと同じ値になる', () async {
    final voice = await SileroVad.load();
    final got = [
      for (var window = 0; window < 62; window++)
        voice(
          Float32List.fromList([
            for (var i = 0; i < SileroVad.window; i++) buzz(window * SileroVad.window + i),
          ]),
        ),
    ];
    // 配布元のONNXのモデルに、同じ音を渡した結果
    const expected = {0: .0108, 11: .2739, 14: .8472, 20: .7967, 40: .0448, 45: .3426, 61: .0068};
    for (final MapEntry(key: window, value: chance) in expected.entries) {
      expect(got[window], closeTo(chance, 1e-3), reason: '$window');
    }
    voice.reset();
    expect(voice(Float32List(SileroVad.window)), closeTo(.0108, 1e-3)); // 前の音が残らない
  });

  group('話し始めと話し終わり', () {
    late List<Object?> heard;
    late SpeechDetector detector;

    setUp(() {
      heard = [];
      detector = SpeechDetector(
        (samples) => samples.last.abs() * 2, // 大きさを、声の確からしさとみなす
        onStart: () => heard.add('start'),
        onEnd: (sound) => heard.add(sound == null ? null : sound.length ~/ 32),
      );
    });

    /// [chance] の確からしさの音を、[ms] ミリ秒ぶん、マイクのように細切れに渡す。
    void hear(int ms, double chance) {
      final pcm = Int16List(16 * ms)..fillRange(0, 16 * ms, (chance * 16384).round());
      final bytes = Uint8List.sublistView(pcm);
      for (var from = 0; from < bytes.length; from += 320) {
        detector.add(Uint8List.sublistView(bytes, from, min(from + 320, bytes.length)));
      }
    }

    test('途中で考えても、1つの質問として届く', () {
      hear(2000, 0);
      hear(800, .9);
      hear(800, .1); // 1秒より短い間
      hear(800, .9);
      expect(heard, ['start']);
      hear(1100, .1);
      expect(heard, ['start', closeTo(500 + 2400 + 320, 100)]); // 前後の余白を含む
      hear(1000, 0);
      hear(600, .9);
      hear(1100, 0);
      expect(heard.length, 4); // 続けて聞ける
    });

    test('物音や短い声は送らない', () {
      hear(1000, 0);
      hear(64, .9);
      hear(1500, 0);
      expect(heard, isEmpty);
      hear(160, .9);
      hear(1500, 0);
      expect(heard, ['start', null]);
    });

    test('途切れなく続く声は、30秒で区切る', () {
      hear(31000, .9);
      expect(heard, ['start', closeTo(30000, 100), 'start']);
    });

    test('やめると、途中の声を捨てる', () {
      hear(800, .9);
      detector.reset();
      hear(1500, 0);
      expect(heard, ['start']);
      expect(detector.speaking, isFalse);
    });
  });
}
