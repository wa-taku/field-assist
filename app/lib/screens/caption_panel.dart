import 'package:material_ui/material_ui.dart';

import '../call/call_controller.dart';
import '../call/caption.dart';
import '../l10n/strings.dart';
import 'theme.dart';

/// 会話の字幕。新しいものが下に付き、さかのぼって読める。
class CaptionPanel extends StatelessWidget {
  const CaptionPanel({super.key, required this.call});

  final CallController call;

  @override
  Widget build(BuildContext context) {
    final items = call.captions.items;
    if (items.isEmpty) {
      final translating =
          call.translation == TranslationStatus.on ||
          call.translation == TranslationStatus.preparing;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            translating ? Strings.of(context).captionsEmpty : '',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView.builder(
      reverse: true, // 新しい字幕が、いつも見える位置に来る
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final caption = items[items.length - 1 - i];
        final mine = caption.speaker == call.me;
        return CaptionTile(
          caption: caption,
          mine: mine,
          // 1対1では誰の発言か明らかなので、3人以上のときだけ名前を出す
          speakerName: !mine && call.peers.length > 1 ? call.nameOf(caption.speaker) : null,
        );
      },
    );
  }
}

class CaptionTile extends StatelessWidget {
  const CaptionTile({super.key, required this.caption, required this.mine, this.speakerName});

  final Caption caption;
  final bool mine;
  final String? speakerName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    // 自分が読む言語の文を大きく出す。相手の発言なら訳、自分の発言なら聞き取られた原文
    final (main, mainLanguage, sub, subLanguage) = mine
        ? (caption.source, caption.sourceLanguage, caption.translation, caption.language)
        : (caption.translation, caption.language, caption.source, caption.sourceLanguage);
    final mainStyle = mine
        ? theme.textTheme.bodyLarge
        : theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600, height: 1.35);
    return Padding(
      padding: EdgeInsets.only(bottom: 14, left: mine ? 48 : 0, right: mine ? 0 : 24),
      child: Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        spacing: 2,
        children: [
          if (mine || speakerName != null)
            Text(
              mine ? Strings.of(context).you : speakerName!,
              style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          Text(
            main.isEmpty ? '…' : main,
            textAlign: mine ? TextAlign.end : TextAlign.start,
            style: mainStyle?.copyWith(locale: textLocale(mainLanguage)),
          ),
          if (sub.isNotEmpty)
            Text(
              sub,
              textAlign: mine ? TextAlign.end : TextAlign.start,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                locale: textLocale(subLanguage),
              ),
            ),
          if (caption.terms.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: mine ? WrapAlignment.end : WrapAlignment.start,
                children: [
                  for (final term in caption.terms)
                    _TermCard(
                      term: term,
                      sourceLanguage: caption.sourceLanguage,
                      language: caption.language,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 用語集に登録された正しい訳。自動翻訳が誤っていても、ここで確認できる。
class _TermCard extends StatelessWidget {
  const _TermCard({required this.term, required this.sourceLanguage, required this.language});

  final Term term;
  final String sourceLanguage;
  final String language;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outline),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: term.source,
              style: TextStyle(color: scheme.onSurfaceVariant, locale: textLocale(sourceLanguage)),
            ),
            TextSpan(
              text: '  →  ',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            TextSpan(
              text: term.target,
              style: TextStyle(fontWeight: FontWeight.w600, locale: textLocale(language)),
            ),
          ],
        ),
      ),
    );
  }
}
