import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 映像の部品（flutter_webrtc）は、取り出した1枚を一時ファイルに書いたまま残す。端末に残さないよう消す。
Future<void> deleteCapturedFile() async {
  try {
    final file = File('${(await getTemporaryDirectory()).path}/captureFrame.png');
    if (await file.exists()) await file.delete();
  } on Object catch (error) {
    debugPrint('could not delete the captured frame: ${error.runtimeType}');
  }
}
