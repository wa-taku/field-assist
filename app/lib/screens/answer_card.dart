import 'dart:typed_data';

import 'package:intl/intl.dart' show Bidi;
import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/languages.dart';
import '../l10n/strings.dart';
import 'answer_reader.dart';
import 'errors.dart';

/// 写真が要る質問なのに、撮れなかった。
class PhotoFailed implements Exception {
  const PhotoFailed();
}

/// AIに質問できなかった理由。[alone] は、通話をせずに1人で使っているとき。
String askErrorMessage(Strings strings, Object error, {required bool alone}) => switch (error) {
  ApiException(code: 'assist_limit') => alone ? strings.askLimitAlone : strings.askLimit,
  ApiException(code: 'assist_unavailable') => strings.askUnavailable,
  ApiException(code: 'assist_timeout') => strings.askTimeout,
  ApiException(code: 'assist_failed') => strings.askFailed,
  ApiException(code: 'voice_language') => strings.voiceLanguageUnsupported,
  ApiException(code: 'voice_failed') => strings.hearingFailed,
  final ApiException other => errorMessage(strings, other),
  PhotoFailed() => strings.handsFreePhotoMissed,
  _ => strings.askFailed,
};

/// AIへの質問と、その答え。
class AnswerCard extends StatelessWidget {
  const AnswerCard({
    super.key,
    required this.asked,
    required this.byVoice,
    required this.picture,
    required this.answer,
    required this.language,
    required this.busy,
    required this.error,
    required this.reader,
    this.onDrop,
  });

  final String asked;
  final bool byVoice;

  /// 送った画像（JPEG）。なければ、言葉だけで質問した。
  final Uint8List? picture;
  final String answer;

  /// 答えの言語。
  final String language;
  final bool busy;
  final String? error;

  /// 読み上げ。nullなら、声を使わない。
  final AnswerReader? reader;

  /// 圏外なので、質問を預かって、つながるのを待っている。押すと、送らずに捨てる。
  final VoidCallback? onDrop;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context);
    final quiet = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                if (picture case final picture?)
                  Image.memory(
                    picture,
                    width: 96,
                    height: 72,
                    fit: BoxFit.contain,
                    semanticLabel: strings.askedPicture,
                  ),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        if (byVoice)
                          const WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Padding(
                              padding: EdgeInsetsDirectional.only(end: 4),
                              child: Icon(Icons.mic, size: 16),
                            ),
                          ),
                        TextSpan(text: asked),
                      ],
                    ),
                    style: quiet,
                    textDirection: Bidi.detectRtlDirectionality(asked)
                        ? TextDirection.rtl
                        : TextDirection.ltr,
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    strings.aiAnswer,
                    style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary),
                  ),
                ),
                if (reader case final reader? when reader.hasSound)
                  IconButton(
                    tooltip: reader.reading ? strings.stopReading : strings.readAgain,
                    onPressed: reader.reading ? reader.stop : reader.replay,
                    icon: Icon(reader.reading ? Icons.stop_circle_outlined : Icons.replay),
                  ),
              ],
            ),
            if (answer.isNotEmpty)
              // SelectableTextは、ブラウザ版では、画面の読み上げ機能に中身が伝わらない
              SelectionArea(
                child: Text(
                  answer,
                  textDirection: textDirection(language),
                  style: theme.textTheme.bodyLarge?.copyWith(locale: textLocale(language)),
                ),
              )
            else if (onDrop case final onDrop?)
              WaitingForLink(onDrop: onDrop)
            else if (busy)
              Text(strings.aiThinking),
            if (reader?.failed ?? false) Text(strings.readingFailed, style: quiet),
            if (error case final error?)
              Text(error, style: TextStyle(color: theme.colorScheme.error))
            else if (!busy)
              Text(strings.aiCaution, style: quiet),
          ],
        ),
      ),
    );
  }
}

/// 質問を預かって、つながるのを待っていること。
class WaitingForLink extends StatelessWidget {
  const WaitingForLink({super.key, required this.onDrop});

  final VoidCallback onDrop;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Semantics(
          liveRegion: true,
          child: Row(
            spacing: 8,
            children: [
              const Icon(Icons.schedule_send_outlined, size: 20),
              Expanded(child: Text(strings.waitingForLink)),
            ],
          ),
        ),
        OutlinedButton(onPressed: onDrop, child: Text(strings.dontSend)),
      ],
    );
  }
}
