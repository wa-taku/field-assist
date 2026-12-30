import 'dart:math';
import 'dart:typed_data';

/// 高さ（Hz）の違う短い音を、順に続けた知らせの音（WAV）。[decay] が小さいほど、音が長く残る。
Uint8List tones(
  List<double> notes, {
  int milliseconds = 80,
  double volume = 0.27,
  double decay = 40,
}) {
  const rate = 24000;
  final each = rate * milliseconds ~/ 1000, count = each * notes.length;
  final data = ByteData(44 + count * 2);
  void text(int at, String value) {
    for (var i = 0; i < 4; i++) {
      data.setUint8(at + i, value.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  data.setUint32(4, 36 + count * 2, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  data
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, count * 2, Endian.little);
  for (var i = 0; i < count; i++) {
    final at = i % each / rate;
    final wave = sin(2 * pi * notes[i ~/ each] * at) * exp(-at * decay);
    data.setInt16(44 + i * 2, (wave * volume * 32767).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}
