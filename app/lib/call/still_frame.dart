import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStreamTrack;
import 'package:path_provider/path_provider.dart';

/// 映像のいまの1枚を取り出す。
Future<ui.Image> captureFrame(MediaStreamTrack track) async {
  final Uint8List file;
  try {
    file = (await track.captureFrame()).asUint8List();
  } finally {
    await _deleteCapturedFile();
  }
  final codec = await ui.instantiateImageCodec(file);
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  return image;
}

/// 映像の部品（flutter_webrtc）は、取り出した1枚を一時ファイルに書いたまま残す。端末に残さないよう消す。
Future<void> _deleteCapturedFile() async {
  try {
    final file = File('${(await getTemporaryDirectory()).path}/captureFrame.png');
    if (await file.exists()) await file.delete();
  } on Object catch (error) {
    debugPrint('could not delete the captured frame: ${error.runtimeType}');
  }
}
