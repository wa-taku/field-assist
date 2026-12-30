import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/settings.dart';
import '../devices/devices.dart';
import '../l10n/strings.dart';
import 'errors.dart';

/// 声で質問し、答えを声で聞くための部品。
class AskVoice {
  const AskVoice({
    required this.input,
    required this.output,
    required this.hear,
    required this.settings,
  });

  final VoiceInput input;
  final VoiceOutput output;

  /// 声を文字にする。何も聞き取れなければ空。
  final Future<String> Function(Uint8List sound) hear;
  final Settings settings;
}

enum _Stage { idle, opening, listening, hearing }

/// 声で質問するボタン。押すと録り始め、もう一度押すと、文字にして [onHeard] に渡す。
class VoiceBar extends StatefulWidget {
  const VoiceBar({
    super.key,
    required this.voice,
    required this.enabled,
    required this.asked,
    required this.answering,
    required this.onStart,
    required this.onActive,
    required this.onHeard,
  });

  final AskVoice voice;
  final bool enabled;

  /// 直前の質問も声だった。聞き違えていたときの直し方を知らせる。
  final bool asked;

  /// その答えを受け取っている途中。押すと、答えをやめて言い直す。
  final bool answering;

  /// マイクを開く前に呼ぶ。読み上げを止めて、マイクに入らないようにする。
  final VoidCallback onStart;

  /// 録り始めてから文字になるまでの間、true。
  final ValueChanged<bool> onActive;
  final ValueChanged<String> onHeard;

  @override
  State<VoiceBar> createState() => _VoiceBarState();
}

class _VoiceBarState extends State<VoiceBar> {
  final _level = ValueNotifier(0.0);
  _Stage _stage = _Stage.idle;
  String? _problem;
  Timer? _limit;

  /// 始めるか、やめるたびに変わる。やめた後に届いた結果を使わない。
  int _turn = 0;
  late final _lifecycle = AppLifecycleListener(onHide: _cancel); // 離れている間は、録らない

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  @override
  void dispose() {
    _turn++;
    _lifecycle.dispose();
    _limit?.cancel();
    unawaited(widget.voice.input.cancel());
    _level.dispose();
    super.dispose();
  }

  void _go(_Stage stage, [String? problem]) {
    final wasActive = _stage != _Stage.idle, active = stage != _Stage.idle;
    setState(() {
      _stage = stage;
      _problem = problem;
    });
    if (active != wasActive) widget.onActive(active);
  }

  Future<void> _start() async {
    final turn = ++_turn, input = widget.voice.input, strings = Strings.of(context);
    widget.onStart();
    _level.value = 0;
    _go(_Stage.opening);
    try {
      await input.start((level) {
        if (turn == _turn) _level.value = level;
      });
    } on Object catch (error) {
      debugPrint('could not open the mic: $error');
      if (turn == _turn) _go(_Stage.idle, strings.micUnavailable);
      return;
    }
    if (turn != _turn) return input.cancel();
    unawaited(HapticFeedback.mediumImpact());
    _limit = Timer(voiceLimit, _finish);
    _go(_Stage.listening);
  }

  Future<void> _finish() async {
    final turn = _turn, strings = Strings.of(context);
    _limit?.cancel();
    _go(_Stage.hearing);
    unawaited(HapticFeedback.mediumImpact());
    try {
      final sound = await widget.voice.input.stop();
      if (turn != _turn) return;
      final text = sound.isEmpty ? '' : await widget.voice.hear(sound);
      if (turn != _turn) return;
      _go(_Stage.idle, text.isEmpty ? strings.notHeard : null);
      if (text.isNotEmpty) widget.onHeard(text);
    } on Object catch (error) {
      if (turn != _turn) return;
      _go(_Stage.idle, switch (error) {
        ApiException(code: 'assist_limit') => strings.askLimitAlone,
        ApiException(code: 'assist_unavailable') => strings.askUnavailable,
        ApiException(code: 'voice_language') => strings.voiceLanguageUnsupported,
        ApiException(code: 'voice_failed') => strings.hearingFailed,
        final ApiException other => errorMessage(strings, other),
        _ => strings.hearingFailed,
      });
    }
  }

  void _cancel() {
    if (_stage == _Stage.idle) return;
    _turn++;
    _limit?.cancel();
    unawaited(widget.voice.input.cancel());
    _go(_Stage.idle);
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context), colors = theme.colorScheme;
    final listening = _stage == _Stage.listening, active = _stage != _Stage.idle;
    final waiting = active && !listening;
    final message = switch (_stage) {
      _Stage.opening => strings.openingMic,
      _Stage.listening => strings.speakNow,
      _Stage.hearing => strings.hearing,
      _Stage.idle => _problem ?? (widget.asked ? strings.speakAgainHint : strings.askByVoiceHint),
    };
    return Material(
      color: colors.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Semantics(
              liveRegion: active || _problem != null,
              child: Text(
                message,
                style: active
                    ? theme.textTheme.titleMedium
                    : theme.textTheme.bodySmall?.copyWith(
                        color: _problem == null ? colors.onSurfaceVariant : colors.error,
                      ),
              ),
            ),
            if (listening)
              ExcludeSemantics(
                child: ValueListenableBuilder(
                  valueListenable: _level,
                  builder: (context, level, _) => LinearProgressIndicator(
                    value: level,
                    minHeight: 8,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: FilledButton.icon(
                    // 手袋をしたままでも押せる高さにする
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(56),
                      backgroundColor: listening ? colors.error : null,
                      foregroundColor: listening ? colors.onError : null,
                    ),
                    onPressed: listening
                        ? _finish
                        : active || !widget.enabled
                        ? null
                        : _start,
                    icon: waiting
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(listening ? Icons.stop : Icons.mic),
                    label: Text(
                      listening
                          ? strings.finishSpeaking
                          : widget.asked && widget.answering
                          ? strings.speakAgain
                          : strings.askByVoice,
                    ),
                  ),
                ),
                if (active)
                  IconButton.outlined(
                    tooltip: strings.cancelSpeaking,
                    constraints: const BoxConstraints.tightFor(width: 56, height: 56),
                    onPressed: _cancel,
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
