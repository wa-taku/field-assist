import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 電話などに音声を使われて、話せなくなったか。変わるたびに届く。
///
/// ブラウザでは分からないので、何も届かない。
Stream<bool> watchHold() {
  final known =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  if (kIsWeb || !known) return const Stream.empty();
  return const EventChannel('remote_assist/hold').receiveBroadcastStream().cast<bool>();
}
