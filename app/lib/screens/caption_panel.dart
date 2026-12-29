import 'package:material_ui/material_ui.dart';

import '../call/call_controller.dart';
import '../call/caption.dart';
import '../core/languages.dart';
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
        child: SingleChildScrollView(
          primary: false,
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
        // 幅は文の長さに合わせ、左右に寄せて、どちらの発言かを見分けられるようにする
        return Align(
          alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
          child: CaptionTile(
            caption: caption,
            mine: mine,
            // 1対1では誰の発言か明らかなので、3人以上のときだけ名前を出す
            speakerName: !mine && call.peers.length > 1 ? call.nameOf(caption.speaker) : null,
          ),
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
    final strings = Strings.of(context), theme = Theme.of(context), scheme = theme.colorScheme;
    // 右から左に書く言語の文は、どちらの発言でも右にそろえる
    TextDirection direction(String language) =>
        languages[language]?.rtl ?? false ? TextDirection.rtl : TextDirection.ltr;
    TextAlign align(String language) =>
        mine || direction(language) == TextDirection.rtl ? TextAlign.right : TextAlign.left;
    // 自分が読む言語の文を大きく出す。相手の発言なら訳、自分の発言なら聞き取られた原文
    final translation = caption.translation.isEmpty
        ? Text(
            caption.missed ? strings.notTranslated : strings.translating,
            textAlign: mine ? TextAlign.right : TextAlign.left,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: caption.missed ? liveColorOn(theme.brightness) : scheme.onSurfaceVariant,
            ),
          )
        : Text(
            caption.translation,
            textAlign: align(caption.language),
            textDirection: direction(caption.language),
            style:
                (mine
                        ? theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)
                        : theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                            height: 1.35,
                          ))
                    ?.copyWith(locale: textLocale(caption.language)),
          );
    final source = caption.source.isEmpty
        ? null
        : Text(
            caption.source,
            textAlign: align(caption.sourceLanguage),
            textDirection: direction(caption.sourceLanguage),
            style:
                (mine
                        ? theme.textTheme.bodyLarge
                        : theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant))
                    ?.copyWith(locale: textLocale(caption.sourceLanguage)),
          );
    return Container(
      margin: EdgeInsets.only(bottom: 10, left: mine ? 48 : 0, right: mine ? 0 : 24),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: mine
            ? scheme.primaryContainer.withValues(
                alpha: theme.brightness == Brightness.dark ? 0.35 : 0.2,
              )
            : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        spacing: 3,
        children: [
          if (mine || speakerName != null)
            Text(
              mine ? strings.you : speakerName!,
              style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
          if (mine) ...[?source, translation] else ...[translation, ?source],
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
