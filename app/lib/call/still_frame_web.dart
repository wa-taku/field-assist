import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dart_webrtc/dart_webrtc.dart' show MediaStreamTrack, MediaStreamTrackWeb;
import 'package:web/web.dart' as web;

/// 映像のいまの1枚を取り出す。
///
/// 映像の部品が使うブラウザーの機能（ImageCapture）は、届いた映像では何度も失敗するので、
/// 画面に出さない再生用の要素に映してから写し取る。
Future<ui.Image> captureFrame(MediaStreamTrack track) async {
  final video = web.HTMLVideoElement()
    ..muted = true
    ..playsInline = true
    ..srcObject = web.MediaStream([(track as MediaStreamTrackWeb).jsTrack].toJS);
  try {
    final ready = video.onLoadedData.first;
    await video.play().toDart;
    if (video.readyState < web.HTMLMediaElement.HAVE_CURRENT_DATA) await ready;
    final width = video.videoWidth, height = video.videoHeight;
    final canvas = web.HTMLCanvasElement()
      ..width = width
      ..height = height;
    final picture = canvas.getContext('2d')! as web.CanvasRenderingContext2D
      ..drawImage(video, 0, 0);
    // 画像ファイルの形にすると、遅い端末では1秒以上かかるので、画素のまま渡す
    final pixels = picture.getImageData(0, 0, width, height).data.toDart;
    final image = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      Uint8List.sublistView(pixels),
      width,
      height,
      ui.PixelFormat.rgba8888,
      image.complete,
    );
    return await image.future;
  } finally {
    // 元の映像は止めずに、この要素だけを片付ける
    video
      ..pause()
      ..srcObject = null;
  }
}
