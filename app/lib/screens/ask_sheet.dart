import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../call/still.dart';
import '../core/api_client.dart';
import '../core/server_link.dart';
import '../l10n/strings.dart';
import 'answer_card.dart';
import 'answer_reader.dart';
import 'ask_voice.dart';
import 'notice_bar.dart';
import 'read_aloud_button.dart';
import 'theme.dart';

/// 映像の長い辺がこれより短いと、銘板などの細かい文字を読み違えやすい。
const _coarse = 960;

/// 映像の1枚か、撮った写真について、AIに質問する。答えは、質問した人だけに見える。
class AskSheet extends StatefulWidget {
  const AskSheet({
    super.key,
    required this.link,
    required this.capture,
    required this.ask,
    required this.language,
    this.alone = false,
    this.voice,
  });

  /// 圏外の間は、質問を預かり、つながったら送る。
  final ServerLink link;

  /// 質問する1枚を取り込む。nullなら取りやめで、いまの1枚を残す。
  final Future<ui.Image?> Function() capture;

  /// 通話をせずに、1人で使っている。
  final bool alone;

  /// JPEGと質問を送り、答えをできた分から受け取る。
  final Stream<AnswerPart> Function(Uint8List image, String question) ask;

  /// 答えの言語。
  final String language;

  /// nullなら、文字だけで聞く。
  final AskVoice? voice;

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

  /// 送るか、言い直すたびに変わる。言い直した後に、前の質問を送らない。
  int _turn = 0;

  /// 質問を預かって、つながるのを待っている。
  bool _waiting = false;
  StreamSubscription<AnswerPart>? _answers;

  /// 声で質問している途中。
  bool _speaking = false;

  /// 最後の質問を、声でした。
  bool _byVoice = false;
  late final AnswerReader? _reader = switch (widget.voice) {
    final voice? => AnswerReader(voice.output)..addListener(() => setState(() {})),
    null => null,
  };

  @override
  void initState() {
    super.initState();
    unawaited(_capture());
  }

  @override
  void dispose() {
    unawaited(_answers?.cancel());
    _reader?.dispose();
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

  /// 声で質問し直す前に、答えと読み上げを止める。途中までの答えは、誤解のもとなので消す。
  void _stopAnswer() {
    _turn++;
    unawaited(_answers?.cancel());
    _reader?.stop();
    if (!_busy) return;
    setState(() {
      _busy = _waiting = false;
      _asked = _answer = '';
    });
  }

  void _heard(String text) {
    _question.text = text; // 聞き違いを、文字でも直せるようにする
    unawaited(_send(text, byVoice: true));
  }

  Future<void> _send(String question, {bool byVoice = false}) async {
    final still = _still, text = question.trim();
    if (still == null || text.isEmpty || _busy) return;
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _reader?.clear();
    final turn = ++_turn;
    setState(() {
      _busy = true;
      _byVoice = byVoice;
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
      if (turn == _turn) _fail(const ApiException('assist_failed'));
      return;
    }
    if (!mounted || turn != _turn) return; // 用意している間に、言い直した
    setState(() => _sent = image);
    _answers = widget.link
        .keep(() => widget.ask(image, text), onWait: _onWait)
        .listen(
          (part) {
            if (part.sound case final sound?) {
              _reader?.add(sound, play: widget.voice!.settings.readAloud);
            }
            if (part.silent) _reader?.fail();
            if (part.text.isNotEmpty) setState(() => _answer += part.text);
          },
          onError: _fail,
          onDone: () => setState(() => _busy = false),
          cancelOnError: true,
        );
  }

  void _onWait(bool waiting) => setState(() {
    _waiting = waiting;
    if (!waiting) return;
    // 途中まで届いた答えは、つながった後に、初めから届き直す
    _answer = '';
    _reader?.clear();
  });

  void _fail(Object error) {
    if (!mounted) return;
    final strings = Strings.of(context);
    _reader?.stop();
    setState(() {
      _busy = _waiting = false;
      _error = askErrorMessage(strings, error, alone: widget.alone);
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        children: [
          // 通話中は、この画面が通話の知らせを隠している
          if (!widget.alone)
            ListenableBuilder(
              listenable: widget.link,
              builder: (context, _) => widget.link.offline
                  ? NoticeBar.offline(title: strings.offline, hint: strings.offlineAskHint)
                  : const SizedBox.shrink(),
            ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(strings.askAi, style: Theme.of(context).textTheme.titleMedium),
                ),
                if (widget.voice case final voice?)
                  ReadAloudButton(settings: voice.settings, onOff: _reader?.stop),
                IconButton(
                  tooltip: strings.retake,
                  onPressed: _busy || _speaking ? null : _capture,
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
                final voice = widget.voice;
                final wide =
                    constraints.maxWidth > constraints.maxHeight && constraints.maxWidth > 600;
                // 文字を打つ間は、キーボードで狭くなるので出さない
                final talk = voice == null || MediaQuery.viewInsetsOf(context).bottom > 0
                    ? _talk(strings)
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: _talk(strings)),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: constraints.maxHeight * (wide ? 0.7 : 0.45),
                            ),
                            child: VoiceBar(
                              voice: voice,
                              enabled: _still != null,
                              asked: _byVoice && _asked.isNotEmpty,
                              answering: _busy,
                              onStart: _stopAnswer,
                              onActive: (active) => setState(() => _speaking = active),
                              onHeard: _heard,
                            ),
                          ),
                        ],
                      );
                if (wide) {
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
    final theme = Theme.of(context), ready = _still != null && !_busy && !_speaking;
    final quiet = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.all(16),
      children: [
        // 質問した後に、動かさなくても答えが見えるよう、上に出す
        if (_asked.isNotEmpty) ...[
          AnswerCard(
            asked: _asked,
            byVoice: _byVoice,
            picture: _sent,
            answer: _answer,
            language: widget.language,
            busy: _busy,
            error: _error,
            reader: _reader,
            onDrop: _waiting ? _stopAnswer : null,
          ),
          const SizedBox(height: 16),
        ],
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
          maxLength: 600,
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
}
