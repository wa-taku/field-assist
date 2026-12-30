import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../call/still.dart';
import '../core/api_client.dart';
import '../core/settings.dart';
import '../core/speech_detector.dart';
import '../devices/devices.dart';
import '../devices/tones.dart';
import '../l10n/strings.dart';
import 'answer_card.dart';
import 'answer_reader.dart';
import 'fit_text.dart';
import 'read_aloud_button.dart';
import 'screen_awake.dart';

enum HandsFreeStage {
  off,
  opening,

  /// 話しかけられるのを待っている。
  waiting,

  /// 声が聞こえている。
  listening,

  /// 話し終わった声を送り、写真が要るかなどの判断を待っている。
  hearing,

  /// 答えを受け取っているか、読み上げている。
  answering,
}

/// ボタンを押さずに、声だけでAIに聞く。
///
/// マイクを入れたまま、話し終わりを端末の中で見つけて送る。写真が要るか、そもそも自分への質問かは、
/// AIが決める。読み上げの声を拾わないよう、鳴らす間はマイクを放し、終わるとまた聞き始める。
class HandsFree extends ChangeNotifier {
  HandsFree({
    required this._input,
    required VoiceOutput output,
    required this._alerts,
    required this._settings,
    required this._loadVoiceModel,
    required this._send,
    required this._ask,
  }) {
    _output = _QuietOutput(output, _closeMic);
    reader = AnswerReader(_output)..addListener(_onReader);
  }

  final VoiceInput _input;
  final Alerts _alerts;
  final Settings _settings;

  /// 音に声が入っているかを見分けるモデル。
  final Future<double Function(Float32List samples)> Function() _loadVoiceModel;

  /// 声を送り、AIの判断か答えを受け取る。
  final Stream<AnswerPart> Function(Uint8List sound, List<Turn> before) _send;

  /// 写真を添えて質問する。
  final Stream<AnswerPart> Function(Uint8List image, String question, List<Turn> before) _ask;

  late final _QuietOutput _output;
  late final AnswerReader reader;
  final level = ValueNotifier(0.0);

  SpeechDetector? _detector;
  Future<ui.Image> Function()? _shoot;
  HandsFreeStage _stage = HandsFreeStage.off;
  Object? _problem, _error;
  String? _ignored;
  String _asked = '', _answer = '';
  Uint8List? _picture;
  final _before = <Turn>[];

  /// 1つの声への対応が終わるまで、true。その間に届いた次の声は [_next] に取っておく。
  bool _busy = false, _begun = false;
  _Said? _next;

  /// 質問を預かって、つながるのを待っている。
  bool _waitingForLink = false, _toldWaiting = false;

  /// その間に話された、次の声。圏外では周りの話し声かを見分けられないので、いくつか取っておく。
  final _kept = <_Said>[];
  static const _keepMost = 3;
  bool _micOpen = false, _disposed = false;

  /// マイクを開くか放すたびに変わる。
  int _mic = 0;

  /// 使い始めるか、やめるたびに変わる。やめた後に届いた結果を使わない。
  int _turn = 0;
  StreamSubscription<AnswerPart>? _parts;
  Completer<void>? _received;

  HandsFreeStage get stage => _stage;

  /// マイクを使えないか、声を送れなかった理由。
  Object? get problem => _problem;

  /// 直前の声は、質問ではないとAIが判断した。その聞き取った文。
  String? get ignored => _ignored;

  bool get hasAnswer => _asked.isNotEmpty;
  String get asked => _asked;
  String get answer => _answer;
  Uint8List? get picture => _picture;
  Object? get error => _error;
  bool get answering => _busy && _begun;
  bool get waitingForLink => _waitingForLink;

  /// 聞き始める。[shoot] は、いま写っているものを撮る。
  Future<void> open(Future<ui.Image> Function() shoot) async {
    _shoot = shoot;
    if (_stage != HandsFreeStage.off) return;
    _turn++;
    _problem = null;
    unawaited(keepScreenOn(true)); // 画面が消えると、カメラもマイクも止まる
    await _listen();
  }

  /// 聞くのをやめて、マイクを放す。それまでの質問と答えは残す。
  void close([Object? problem]) {
    if (_stage == HandsFreeStage.off) return;
    _turn++;
    _stage = HandsFreeStage.off;
    unawaited(_parts?.cancel());
    if (_received case final received? when !received.isCompleted) received.complete();
    _busy = _begun = _waitingForLink = false;
    _forget();
    reader.stop();
    unawaited(_closeMic());
    unawaited(keepScreenOn(false));
    _go(HandsFreeStage.off, problem);
  }

  /// 預かっている質問を、送らずに捨てる。聞くのは続ける。
  void dropKept() {
    if (!_waitingForLink) return;
    _turn++;
    unawaited(_parts?.cancel());
    if (_received case final received? when !received.isCompleted) received.complete();
    if (_begun) _asked = '';
    _busy = _begun = _waitingForLink = false;
    _forget();
    _resume();
  }

  void _forget() {
    for (final said in [?_next, ..._kept]) {
      said.drop();
    }
    _next = null;
    _kept.clear();
  }

  void _go(HandsFreeStage stage, [Object? problem]) {
    _stage = stage;
    _problem = problem;
    if (!_disposed) notifyListeners();
  }

  // ---- マイク ----

  Future<void> _listen() async {
    final turn = _turn;
    int? mic;
    _go(HandsFreeStage.opening, _problem);
    try {
      final detector = _detector ??= SpeechDetector(
        await _loadVoiceModel(),
        onStart: _onStart,
        onEnd: _onEnd,
      );
      if (turn != _turn || _micOpen) return;
      detector.reset();
      mic = ++_mic;
      _micOpen = true;
      await _input.open((pcm) {
        if (mic != _mic) return;
        level.value = loudness(pcm);
        detector.add(pcm);
      });
    } on Object catch (error) {
      debugPrint('could not listen: $error');
      if (turn == _turn && (mic == null || mic == _mic)) close(error);
      return;
    }
    if (mic != _mic) {
      if (!_micOpen) await _input.close(); // 開くのを待つ間に、やめた
    } else if (_stage == HandsFreeStage.opening) {
      _go(HandsFreeStage.waiting, _problem);
    }
  }

  Future<void> _closeMic() async {
    if (!_micOpen) return;
    _micOpen = false;
    _mic++;
    if (!_disposed) level.value = 0;
    await _input.close();
  }

  void _onStart() {
    if (!_busy) _go(HandsFreeStage.listening);
  }

  void _onEnd(Uint8List? sound) {
    if (sound == null) {
      if (!_busy) _go(HandsFreeStage.waiting);
    } else {
      // 待つ間に、向きが変わることがある。話し終わったときに見ていたものを撮っておく
      final said = _Said(sound, _capture());
      if (!_busy) {
        unawaited(_handle(said));
      } else if (_waitingForLink) {
        if (_kept.length == _keepMost) _kept.removeAt(0).drop();
        _kept.add(said);
      } else {
        _next?.drop();
        _next = said;
      }
    }
  }

  /// 読み上げと対応が終わったら、また聞く。
  void _resume() {
    if (_stage == HandsFreeStage.off) return;
    if (_kept.isNotEmpty) {
      unawaited(_handle(_kept.removeAt(0)));
    } else if (!_micOpen) {
      _next?.drop();
      _next = null;
      unawaited(_listen());
    } else if (_next case final next?) {
      _next = null;
      unawaited(_handle(next));
    } else {
      _go(
        (_detector?.speaking ?? false) ? HandsFreeStage.listening : HandsFreeStage.waiting,
        _problem,
      );
    }
  }

  void _onReader() {
    if (_disposed) return;
    if (_stage != HandsFreeStage.off && !_busy) {
      if (reader.reading) {
        _stage = HandsFreeStage.answering; // 答えをもう一度聞いている
      } else if (_stage == HandsFreeStage.answering) {
        return _resume();
      }
    }
    notifyListeners();
  }

  // ---- 質問と答え ----

  Future<void> _handle(_Said said) async {
    final turn = _turn, sound = said.sound, photo = said.photo;
    _busy = true;
    _begun = _toldWaiting = false;
    _ignored = null;
    _go(HandsFreeStage.hearing);
    var heard = '', needsPhoto = false, ignored = false;
    try {
      await _receive(() => _send(sound, List.of(_before)), (part) {
        heard = part.heard ?? heard;
        needsPhoto |= part.needsPhoto;
        ignored |= part.ignored;
        if (part.text.isNotEmpty && !_begun) _begin(heard);
        _add(part);
      });
      if (turn != _turn) return;
      if (ignored) _ignored = heard.isEmpty ? null : heard;
      if (needsPhoto) await _askWithPhoto(turn, heard, photo);
      if (turn != _turn) return;
      if (_begun && _error == null && _answer.isNotEmpty) _remember();
    } on Object catch (error) {
      if (turn != _turn) return;
      if (error is ApiException && _hopeless.contains(error.code)) return close(error);
      if (_begun) {
        _error = error;
        reader.stop();
      } else {
        _problem = error; // 前の答えは残す
      }
    } finally {
      said.drop();
    }
    _busy = false;
    if (!reader.reading) _resume();
  }

  /// 続けて聞いても、同じ理由で断られるもの。
  static const _hopeless = {
    'assist_limit',
    'assist_unavailable',
    'voice_language',
    'sign_in_required',
  };

  Future<ui.Image?> _capture() async {
    try {
      return await _shoot!();
    } on Object catch (error) {
      debugPrint('could not take a photo: $error');
      return null;
    }
  }

  Future<void> _askWithPhoto(int turn, String question, Future<ui.Image?> photo) async {
    _begin(question);
    final still = await photo;
    if (turn != _turn) return;
    if (still == null) throw const PhotoFailed();
    final image = await encodeStill(still, const ui.Rect.fromLTWH(0, 0, 1, 1));
    if (turn != _turn) return;
    _picture = image;
    notifyListeners();
    if (_settings.readAloud) {
      _output.play(shutterSound).ignore(); // 画面を見ていなくても、撮ったことが分かるように
    }
    await _receive(() => _ask(image, question, List.of(_before)), _add);
  }

  /// 前の答えを消して、新しい質問を見せる。
  void _begin(String question) {
    _begun = true;
    _asked = question;
    _answer = '';
    _picture = _error = null;
    reader.clear();
    _go(HandsFreeStage.answering);
  }

  void _add(AnswerPart part) {
    if (part.sound case final sound?) reader.add(sound, play: _settings.readAloud);
    if (part.silent) reader.fail();
    if (part.text.isEmpty) return;
    _answer += part.text;
    notifyListeners();
  }

  void _remember() {
    if (_before.length == 3) _before.removeAt(0);
    _before.add((question: _asked, answer: _answer.substring(0, min(_answer.length, 2000))));
  }

  /// 届いた分から [use] に渡し、最後まで届くか、やめるまで待つ。圏外なら、つながってから送る。
  Future<void> _receive(Stream<AnswerPart> Function() send, void Function(AnswerPart part) use) {
    final received = _received = Completer<void>();
    _parts = _settings.link
        .keep(send, onWait: _onWait)
        .listen(
          use,
          onError: (Object error) => received.isCompleted ? null : received.completeError(error),
          onDone: () => received.isCompleted ? null : received.complete(),
          cancelOnError: true,
        );
    return received.future;
  }

  void _onWait(bool waiting) {
    _waitingForLink = waiting;
    if (waiting) {
      if (!_toldWaiting) _alerts.lost(); // 画面を見ていなくても、預かったことが分かるように
      _toldWaiting = true;
      _answer = ''; // 途中まで届いた答えは、初めから届き直す
      reader.clear();
      if (_next case final next?) _kept.add(next); // 先に話したものから答える
      _next = null;
      if (!_micOpen) return unawaited(_listen());
    } else {
      _stage = _begun ? HandsFreeStage.answering : HandsFreeStage.hearing;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    close();
    reader.dispose();
    level.dispose();
    super.dispose();
  }
}

/// 話し終わった声と、そのとき見ていたもの。
class _Said {
  _Said(this.sound, this.photo);

  final Uint8List sound;
  final Future<ui.Image?> photo;

  void drop() => unawaited(photo.then((photo) => photo?.dispose()));
}

/// マイクを放してから鳴らす。
class _QuietOutput implements VoiceOutput {
  _QuietOutput(this._output, this._closeMic);

  final VoiceOutput _output;
  final Future<void> Function() _closeMic;
  int _turn = 0;

  @override
  Future<void> play(Uint8List sound) async {
    final turn = ++_turn;
    await _closeMic();
    if (turn == _turn) await _output.play(sound);
  }

  @override
  Future<void> stop() {
    _turn++;
    return _output.stop();
  }
}

/// 写真を撮ったことを知らせる、短い音（WAV）。
final Uint8List shutterSound = tones([990, 1320]);

/// 声だけで使うときの、いまの様子と、マイクの入り切り。
class HandsFreeBar extends StatelessWidget {
  const HandsFreeBar({
    super.key,
    required this.hands,
    required this.settings,
    required this.onToggle,
  });

  final HandsFree hands;
  final Settings settings;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([hands, settings]),
    builder: (context, _) {
      final strings = Strings.of(context), theme = Theme.of(context), colors = theme.colorScheme;
      final stage = switch (hands.stage) {
        // カメラの用意ができたら、マイクも入る
        HandsFreeStage.off when settings.handsFree && hands.problem == null =>
          HandsFreeStage.opening,
        final stage => stage,
      };
      final on = stage != HandsFreeStage.off;
      final problem = switch (hands.problem) {
        null => null,
        final ApiException error => askErrorMessage(strings, error, alone: true),
        _ => strings.micUnavailable,
      };
      final hearing =
          stage == HandsFreeStage.waiting ||
          stage == HandsFreeStage.listening ||
          hands.waitingForLink;
      return Material(
        color: colors.surfaceContainer,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 4,
            children: [
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 6,
                      children: [
                        Semantics(
                          liveRegion: true,
                          child: FitText(switch (stage) {
                            _ when hands.waitingForLink => strings.waitingForLink,
                            HandsFreeStage.off => strings.handsFreeOff,
                            HandsFreeStage.opening => strings.openingMic,
                            HandsFreeStage.waiting => strings.handsFreeWaiting,
                            HandsFreeStage.listening => strings.handsFreeListening,
                            HandsFreeStage.hearing => strings.handsFreeHearing,
                            HandsFreeStage.answering => strings.handsFreeAnswering,
                          }, style: theme.textTheme.titleMedium),
                        ),
                        SizedBox(
                          height: 6,
                          child: hearing
                              ? ExcludeSemantics(
                                  child: ValueListenableBuilder(
                                    valueListenable: hands.level,
                                    builder: (context, level, _) => LinearProgressIndicator(
                                      value: level,
                                      minHeight: 6,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                  ReadAloudButton(settings: settings, onOff: hands.reader.stop),
                  IconButton.filled(
                    tooltip: on ? strings.handsFreeTurnOff : strings.handsFreeTurnOn,
                    isSelected: on,
                    constraints: const BoxConstraints.tightFor(width: 56, height: 56),
                    onPressed: () => onToggle(!on),
                    icon: Icon(on ? Icons.mic : Icons.mic_off),
                  ),
                ],
              ),
              if (hands.waitingForLink)
                OutlinedButton(onPressed: hands.dropKept, child: Text(strings.dontSend)),
              _Note(
                about: strings.handsFreeNote,
                problem: problem,
                ignored: hands.ignored == null ? null : strings.handsFreeIgnored(hands.ignored!),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 声だけで使うときの説明か、いまの知らせ。声をサーバーに送ることの説明は、長い言語でも省かない。
class _Note extends StatelessWidget {
  const _Note({required this.about, required this.problem, required this.ignored});

  final String about;
  final String? problem, ignored;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final theme = Theme.of(context), colors = theme.colorScheme;
      final style = DefaultTextStyle.of(context).style.merge(
        theme.textTheme.bodySmall!.copyWith(
          color: problem == null ? colors.onSurfaceVariant : colors.error,
        ),
      );
      final painter = TextPainter(
        text: TextSpan(text: about, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.localeOf(context),
      )..layout(maxWidth: box.maxWidth);
      final height = painter.height, lines = painter.computeLineMetrics().length;
      painter.dispose();
      // とても大きな文字では、映像が隠れないように、送って読む
      final wide = MediaQuery.orientationOf(context) == Orientation.landscape;
      final limit = MediaQuery.sizeOf(context).height / (wide ? 7 : 5);
      return ConstrainedBox(
        // 知らせが短くても説明の行を空け、上の映像が動かないようにする
        constraints: BoxConstraints(minHeight: min(height, limit), maxHeight: limit),
        child: SingleChildScrollView(
          child: Text(
            problem ?? ignored ?? about,
            // 聞き取った言葉は長くなるので、説明と同じ行の数までにする
            maxLines: problem == null && ignored != null ? max(lines, 2) : null,
            overflow: problem == null && ignored != null ? TextOverflow.ellipsis : null,
            style: style,
          ),
        ),
      );
    },
  );
}
