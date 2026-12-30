import 'package:flutter/widgets.dart';

/// [maxLines] 行までの文字。入らないか、長い単語が途中で折れるときだけ縮める。
class FitText extends StatelessWidget {
  const FitText(
    this.text, {
    super.key,
    this.style,
    this.textAlign = TextAlign.start,
    this.maxLines = 2,
  });

  final String text;
  final TextStyle? style;
  final TextAlign textAlign;
  final int maxLines;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      var style = DefaultTextStyle.of(context).style.merge(this.style);
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.localeOf(context),
        maxLines: maxLines,
      );
      bool fits() {
        painter
          ..text = TextSpan(text: text, style: style)
          ..layout();
        // 幅を決めて並べると、折れた後の長さになる。いちばん長い単語は、並べる前に測る
        if (painter.minIntrinsicWidth > box.maxWidth) return false;
        painter.layout(maxWidth: box.maxWidth);
        return !painter.didExceedMaxLines;
      }

      // 単語の間を空けない言語（クメール語など）では、文の全体が1つの単語に見える。縮めすぎない
      final smallest = style.fontSize! * 0.7;
      while (!fits() && style.fontSize! > smallest) {
        style = style.copyWith(fontSize: style.fontSize! - 0.5, letterSpacing: 0);
      }
      painter.dispose();
      return Text(
        text,
        textAlign: textAlign,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    },
  );
}
