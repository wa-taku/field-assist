import '../call/caption.dart';
import 'devices.dart';

/// 小さな表示先に送る行を作る。入りきらないときは、新しい部分を残す。
///
/// 表示先が対応していない言語ならnullを返す。その場合はスマートフォンだけに表示する。
List<String>? compactLines(Caption caption, DisplayCapabilities display) {
  if (!display.languages.contains(caption.language)) return null;
  final lines = wrapText(caption.translation, display.columns);
  return lines.length <= display.lines ? lines : lines.sublist(lines.length - display.lines);
}

/// 全角2文字分、半角1文字分として、指定の幅で折り返す。英単語の途中では折り返さない。
List<String> wrapText(String text, int columns) {
  final lines = <String>[];
  var line = '';
  // 漢字とかなは1文字ずつ、それ以外は単語ごとに分ける
  for (final match in RegExp(
    r'[\u2E80-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF]|\s+|[^\s\u2E80-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF]+',
  ).allMatches(text.trim())) {
    var piece = match[0]!;
    if (piece.trim().isEmpty) piece = ' ';
    if (_width(line) + _width(piece) > columns) {
      if (line.trim().isNotEmpty) lines.add(line.trimRight());
      line = '';
      if (piece == ' ') continue;
    }
    // 1行に入らない長い単語は、途中で切る
    while (_width(piece) > columns) {
      lines.add(piece.substring(0, columns));
      piece = piece.substring(columns);
    }
    line += piece;
  }
  if (line.trim().isNotEmpty) lines.add(line.trimRight());
  return lines;
}

int _width(String text) => text.runes.fold(0, (sum, rune) => sum + (rune >= 0x2E80 ? 2 : 1));
