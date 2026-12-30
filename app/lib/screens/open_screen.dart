import 'package:material_ui/material_ui.dart';

/// 画面を開く。
///
/// 2つのボタンを同時に押すと、どちらも反応して画面が重なり、カメラやマイクを取り合う。先に押した方だけを開く。
Future<void> openScreen(BuildContext context, Widget screen) async {
  if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
}
