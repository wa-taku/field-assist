import 'package:material_ui/material_ui.dart';

/// 話せない、つながらないなど、見落とすと困ることを知らせる帯。
///
/// 色だけに頼らず、絵と文でも分かるようにする。
class NoticeBar extends StatelessWidget {
  const NoticeBar({
    super.key,
    required this.icon,
    required this.title,
    this.hint,
    required this.background,
    required this.foreground,
  });

  /// 通信が切れている。どの画面でも同じ色にして、ひと目で分かるようにする。
  const NoticeBar.offline({super.key, this.icon = Icons.cloud_off, required this.title, this.hint})
    : background = const Color(0xFFFFC857),
      foreground = const Color(0xFF1F1600);

  /// 通信が戻った。
  const NoticeBar.online({super.key, required this.title})
    : icon = Icons.cloud_done_outlined,
      hint = null,
      background = const Color(0xFF1B6E3C),
      foreground = Colors.white;

  final IconData icon;
  final String title;
  final String? hint;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        width: double.infinity,
        color: background,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          spacing: 12,
          children: [
            Icon(icon, color: foreground),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: text.titleSmall?.copyWith(color: foreground)),
                  if (hint case final hint?)
                    Text(hint, style: text.bodySmall?.copyWith(color: foreground)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
