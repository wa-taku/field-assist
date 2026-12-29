import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../call/still.dart';
import '../core/api_client.dart';
import '../l10n/strings.dart';
import 'errors.dart';
import 'theme.dart';

/// 映像の長い辺がこれより短いと、銘板などの細かい文字を読み違えやすい。
const _coarse = 960;

/// 映像の1枚か、撮った写真について、AIに質問する。答えは、質問した人だけに見える。
class AskSheet extends StatefulWidget {
  const AskSheet({super.key, required this.capture, required this.ask, this.alone = false});

  /// 質問する1枚を取り込む。nullなら取りやめで、いまの1枚を残す。
  final Future<ui.Image?> Function() capture;

  /// 通話をせずに、1人で使っている。
  final bool alone;

  /// JPEGと質問を送り、答えをできた分から受け取る。
  final Stream<String> Function(Uint8List image, String question) ask;

  @override
  State<AskSheet> createState() => _AskSheetState();
}

class _AskSheetState extends State<AskSheet> {
  final _question = TextEditingController();
  final _view = TransformationController();
  final _scroll = ScrollController();
  ui.Image? _still;
  bool _captureFailed = false;
  Size _frame = Size.zero;

  /// 送った画像と、それについての答え。
  Uint8List? _sent;
  String _asked = '';
  String _answer = '';
  String? _error;
  bool _busy = false;
  StreamSubscription<String>? _answers;

  @override
  void initState() {
    super.initState();
    unawaited(_capture());
  }

  @override
  void dispose() {
    unawaited(_answers?.cancel());
    _question.dispose();
    _view.dispose();
    _scroll.dispose();
    _still?.dispose();
    super.dispose();
  }

  Future<void> _capture() async {
    setState(() => _captureFailed = false);
    try {
      final still = await widget.capture();
      if (!mounted) return still?.dispose();
      if (still == null) return;
      setState(() {
        _still?.dispose();
        _still = still;
        _view.value = Matrix4.identity();
      });
    } on Object catch (error) {
      debugPrint('could not capture a frame: $error');
      if (mounted) setState(() => _captureFailed = true);
    }
  }

  /// 枠に見えている範囲。画像全体を0〜1とする。
  Rect get _visible {
    if (_frame.isEmpty) return const Rect.fromLTWH(0, 0, 1, 1);
    final from = _view.toScene(Offset.zero);
    final to = _view.toScene(_frame.bottomRight(Offset.zero));
    return Rect.fromLTRB(
      (from.dx / _frame.width).clamp(0, 1),
      (from.dy / _frame.height).clamp(0, 1),
      (to.dx / _frame.width).clamp(0, 1),
      (to.dy / _frame.height).clamp(0, 1),
    );
  }

  Future<void> _send(String question) async {
    final still = _still, text = question.trim();
    if (still == null || text.isEmpty || _busy) return;
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _busy = true;
      _asked = text;
      _answer = '';
      _error = null;
      _sent = null;
    });
    final Uint8List image;
    try {
      image = await encodeStill(still, _visible);
    } on Object catch (error) {
      debugPrint('could not encode the frame: $error');
      return _fail(const ApiException('assist_failed'));
    }
    if (!mounted) return;
    setState(() => _sent = image);
    _answers = widget
        .ask(image, text)
        .listen(
          (part) => setState(() => _answer += part),
          onError: _fail,
          onDone: () => setState(() => _busy = false),
          cancelOnError: true,
        );
  }

  void _fail(Object error) {
    if (!mounted) return;
    final strings = Strings.of(context);
    setState(() {
      _busy = false;
      _error = switch (error) {
        ApiException(code: 'assist_limit') =>
          widget.alone ? strings.askLimitAlone : strings.askLimit,
        ApiException(code: 'assist_unavailable') => strings.askUnavailable,
        ApiException(code: 'assist_timeout') => strings.askTimeout,
        ApiException(code: 'assist_failed') => strings.askFailed,
        final ApiException other => errorMessage(strings, other),
        _ => strings.askFailed,
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(strings.askAi, style: Theme.of(context).textTheme.titleMedium),
                ),
                IconButton(
                  tooltip: strings.retake,
                  onPressed: _busy ? null : _capture,
                  icon: const Icon(Icons.photo_camera_outlined),
                ),
                IconButton(
                  tooltip: strings.close,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final still = _stillView(strings);
                final talk = _talk(strings);
                if (constraints.maxWidth > constraints.maxHeight && constraints.maxWidth > 600) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: still),
                      Expanded(child: talk),
                    ],
                  );
                }
                return Column(
                  children: [
                    SizedBox(height: constraints.maxHeight * 0.4, child: still),
                    Expanded(child: talk),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _stillView(Strings strings) {
    final still = _still;
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: _captureFailed
            ? SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Text(strings.captureFailed, textAlign: TextAlign.center),
              )
            : still == null
            ? const CircularProgressIndicator()
            : AspectRatio(
                aspectRatio: still.width / still.height,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    _frame = constraints.biggest;
                    return InteractiveViewer(
                      transformationController: _view,
                      maxScale: 5,
                      child: RawImage(image: still, fit: BoxFit.fill),
                    );
                  },
                ),
              ),
      ),
    );
  }

  Widget _talk(Strings strings) {
    final theme = Theme.of(context), ready = _still != null && !_busy;
    final quiet = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.all(16),
      children: [
        // 質問した後に、動かさなくても答えが見えるよう、上に出す
        if (_asked.isNotEmpty) ...[_answerCard(strings, theme, quiet), const SizedBox(height: 16)],
        if (_still case final still? when max(still.width, still.height) < _coarse) ...[
          Text(
            widget.alone ? strings.coarsePhoto : strings.coarsePicture,
            style: TextStyle(color: liveColorOn(theme.brightness)),
          ),
          const SizedBox(height: 8),
        ],
        Text(widget.alone ? strings.askHintAlone : strings.askHint, style: quiet),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final question in [
              if (widget.alone) strings.askWhat,
              strings.askModel,
              strings.askGauge,
              strings.askSign,
              strings.askCompare,
            ])
              ActionChip(
                label: Text(question, softWrap: true, maxLines: 3),
                onPressed: ready ? () => _send(question) : null,
              ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _question,
          maxLength: 300,
          minLines: 1,
          maxLines: 3,
          textInputAction: TextInputAction.send,
          onSubmitted: _send,
          decoration: InputDecoration(
            labelText: strings.askQuestion,
            counterText: '',
            suffixIcon: IconButton(
              tooltip: strings.askSend,
              onPressed: ready ? () => _send(_question.text) : null,
              icon: const Icon(Icons.send),
            ),
          ),
        ),
      ],
    );
  }

  Widget _answerCard(Strings strings, ThemeData theme, TextStyle? quiet) => Card(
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
              if (_sent case final sent?)
                Image.memory(
                  sent,
                  width: 96,
                  height: 72,
                  fit: BoxFit.contain,
                  semanticLabel: strings.askedPicture,
                ),
              Expanded(child: Text(_asked, style: quiet)),
            ],
          ),
          Text(
            strings.aiAnswer,
            style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary),
          ),
          if (_answer.isNotEmpty)
            SelectableText(_answer, style: theme.textTheme.bodyLarge)
          else if (_busy)
            Text(strings.aiThinking),
          if (_error case final error?)
            Text(error, style: TextStyle(color: theme.colorScheme.error))
          else if (!_busy)
            Text(strings.aiCaution, style: quiet),
        ],
      ),
    ),
  );
}
