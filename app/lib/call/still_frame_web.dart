import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_webrtc/dart_webrtc.dart' show MediaStreamTrack, MediaStreamTrackWeb;
import 'package:web/web.dart' as web;

/// 映像のいまの1枚を、画像ファイルの形で取り出す。
///
/// 映像の部品が使うブラウザーの機能（ImageCapture）は、届いた映像では何度も失敗するので、
/// 画面に出さない再生用の要素に映してから写し取る。
Future<Uint8List> captureFrame(MediaStreamTrack track) async {
  final video = web.HTMLVideoElement()
    ..muted = true
    ..playsInline = true
    ..srcObject = web.MediaStream([(track as MediaStreamTrackWeb).jsTrack].toJS);
  try {
    final ready = video.onLoadedData.first;
    await video.play().toDart;
    if (video.readyState < web.HTMLMediaElement.HAVE_CURRENT_DATA) await ready;
    final canvas = web.HTMLCanvasElement()
      ..width = video.videoWidth
      ..height = video.videoHeight;
    (canvas.getContext('2d')! as web.CanvasRenderingContext2D).drawImage(video, 0, 0);
    final blob = Completer<web.Blob?>();
    canvas.toBlob(((web.Blob? b) => blob.complete(b)).toJS);
    final image = await blob.future;
    if (image == null) throw StateError('could not encode the frame');
    return (await image.arrayBuffer().toDart).toDart.asUint8List();
  } finally {
    // 元の映像は止めずに、この要素だけを片付ける
    video
      ..pause()
      ..srcObject = null;
  }
}
