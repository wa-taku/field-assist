import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;
import 'package:livekit_client/livekit_client.dart' show VideoTrack;

import 'still_file.dart' if (dart.library.js_interop) 'still_file_web.dart';

/// AIに送る画像の長い辺。配信の映像は1280×720なので、切り出さなければそのまま送る。
const _longEdge = 1280;

/// 映像のいまの1枚を取り出す。
Future<ui.Image> captureStill(VideoTrack track) async {
  try {
    // 映像が止まっていると、次の1枚が来るまで返ってこない
    final frame = await track.mediaStreamTrack.captureFrame().timeout(const Duration(seconds: 5));
    final codec = await ui.instantiateImageCodec(frame.asUint8List());
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    return image;
  } finally {
    await deleteCapturedFile();
  }
}

/// [area]（全体を0〜1とした範囲）を切り出して、JPEGにする。
Future<Uint8List> encodeStill(ui.Image image, ui.Rect area) async {
  final source = ui.Rect.fromLTRB(
    area.left * image.width,
    area.top * image.height,
    area.right * image.width,
    area.bottom * image.height,
  );
  final scale = min(1.0, _longEdge / source.longestSide);
  final width = max(1, (source.width * scale).round());
  final height = max(1, (source.height * scale).round());
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    image,
    source,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  final part = await picture.toImage(width, height);
  picture.dispose();
  final pixels = await part.toByteData();
  part.dispose();
  return img.encodeJpg(
    img.Image.fromBytes(width: width, height: height, bytes: pixels!.buffer, numChannels: 4),
    quality: 85,
  );
}
