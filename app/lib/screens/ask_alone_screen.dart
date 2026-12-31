import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart' show openAppSettings;

import '../core/api_client.dart';
import '../core/server_link.dart';
import '../core/settings.dart';
import '../core/silero_vad.dart';
import '../devices/devices.dart';
import '../l10n/strings.dart';
import 'answer_card.dart';
import 'ask_sheet.dart';
import 'ask_voice.dart';
import 'hands_free.dart';
import 'theme.dart';

/// 通話をせずに、写真を撮ってAIに聞く。
class AskAloneScreen extends StatefulWidget {
  const AskAloneScreen({
    super.key,
    required this.settings,
    required this.camera,
    required this.voiceInput,
    required this.voiceOutput,
    required this.alerts,
    this.loadVoiceModel = loadSileroVad,
  });

  final Settings settings;
  final PhotoInput camera;
  final VoiceInput voiceInput;
  final VoiceOutput voiceOutput;
  final Alerts alerts;

  /// 音に声が入っているかを見分けるモデル。
  final Future<double Function(Float32List samples)> Function() loadVoiceModel;

  @override
  State<AskAloneScreen> createState() => _AskAloneScreenState();
}

class _AskAloneScreenState extends State<AskAloneScreen> {
  Completer<ui.Image?> _photo = Completer();
  bool _shooting = true;
  bool _hasPhoto = false;

  @override
  void initState() {
    super.initState();
    widget.settings.link.use = LinkUse.asking;
  }

  @override
  void dispose() {
    widget.settings.link.use = LinkUse.none;
    super.dispose();
  }

  Future<ui.Image?> _shoot() {
    if (!_shooting) {
      setState(() {
        _photo = Completer();
        _shooting = true;
      });
    }
    return _photo.future;
  }

  /// [photo] がnullなら、撮るのをやめて、前の写真と答えに戻る。
  void _shot(ui.Image? photo) {
    if (photo == null && !_hasPhoto) return Navigator.of(context).pop();
    _photo.complete(photo);
    setState(() {
      _shooting = false;
      _hasPhoto = true;
    });
  }

  bool get _aloud => widget.settings.canAskByVoice && widget.settings.readAloud;

  Stream<AnswerPart> _ask(Uint8List image, String question, [List<Turn> before = const []]) =>
      widget.settings.api.askAlone(
        image: image,
        question: question,
        language: widget.settings.language,
        scene: widget.settings.scene,
        aloud: _aloud,
        before: before,
      );

  Future<String> _hear(Uint8List sound) => widget.settings.api.hear(
    sound: sound,
    language: widget.settings.language,
    scene: widget.settings.scene,
  );

  late final _voice = widget.settings.canAskByVoice
      ? AskVoice(
          input: widget.voiceInput,
          output: widget.voiceOutput,
          hear: _hear,
          settings: widget.settings,
        )
      : null;

  HandsFree _handsFree() => HandsFree(
    input: widget.voiceInput,
    output: widget.voiceOutput,
    alerts: widget.alerts,
    settings: widget.settings,
    loadVoiceModel: widget.loadVoiceModel,
    send: (sound, before) => widget.settings.api.askHandsFree(
      sound: sound,
      language: widget.settings.language,
      scene: widget.settings.scene,
      aloud: _aloud,
      before: before,
    ),
    ask: _ask,
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_shooting || !_hasPhoto,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _shot(null);
    },
    child: Stack(
      children: [
        Visibility(
          visible: !_shooting,
          maintainState: true, // 撮り直すのをやめたときに、前の答えに戻れるようにする
          child: Scaffold(
            body: SafeArea(
              child: AskSheet(
                link: widget.settings.link,
                capture: _shoot,
                ask: _ask,
                language: widget.settings.language,
                alone: true,
                voice: _voice,
              ),
            ),
          ),
        ),
        // カメラは、撮る間だけ使う
        if (_shooting)
          Theme(
            data: appTheme(Brightness.dark),
            child: _Shutter(
              settings: widget.settings,
              camera: widget.camera,
              handsFree: widget.settings.canAskByVoice ? _handsFree : null,
              onShot: _shot,
            ),
          ),
      ],
    ),
  );
}

/// 写真を1枚撮る。声だけで使えるときは、撮るところから答えを聞くところまで、この画面で済む。
class _Shutter extends StatefulWidget {
  const _Shutter({
    required this.settings,
    required this.camera,
    required this.handsFree,
    required this.onShot,
  });

  final Settings settings;
  final PhotoInput camera;

  /// nullなら、声だけでは使えない。
  final HandsFree Function()? handsFree;
  final ValueChanged<ui.Image?> onShot;

  @override
  State<_Shutter> createState() => _ShutterState();
}

class _ShutterState extends State<_Shutter> {
  lk.VideoTrack? _finder;
  bool _opening = false, _ready = false, _unavailable = false;

  /// 撮影か、カメラの切り替えの途中。
  bool _busy = false;
  bool _missed = false;

  /// アプリを離れている間は、カメラを放す。
  bool _hidden = false;
  late final HandsFree? _hands = widget.handsFree?.call();
  late final _lifecycle = AppLifecycleListener(
    onHide: () {
      _hidden = true;
      _hands?.close();
      _release();
    },
    onShow: () {
      _hidden = false;
      _ready ? _listen() : unawaited(_open());
    },
  );

  @override
  void initState() {
    super.initState();
    _lifecycle;
    _hands;
    unawaited(_open());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _hands?.dispose();
    if (_ready) unawaited(widget.camera.close());
    super.dispose();
  }

  /// カメラを放す。撮影か切り替えの途中なら、それが終わってから放す。
  void _release() {
    if (!_ready || _busy) return;
    setState(() => _ready = false);
    unawaited(widget.camera.close());
  }

  /// マイクの許可を長く待つことがあるので、カメラの準備とは分けて進める。
  void _listen() {
    if (widget.settings.handsFree) unawaited(_hands?.open(widget.camera.take));
  }

  Future<void> _open() async {
    if (_opening) return;
    _opening = true;
    if (_unavailable) setState(() => _unavailable = false);
    try {
      final finder = await widget.camera.open();
      if (!mounted || _hidden) return await widget.camera.close();
      setState(() {
        _finder = finder;
        _ready = true;
      });
      _listen();
    } on Object catch (error) {
      debugPrint('could not open the camera: $error');
      if (mounted) setState(() => _unavailable = true);
    } finally {
      _opening = false;
      // 離れている間に開いたカメラを放し終える前に、戻ってきた
      if (mounted && !_hidden && !_ready && !_unavailable) unawaited(_open());
    }
  }

  void _toggleHandsFree(bool on) {
    unawaited(widget.settings.setHandsFree(on));
    if (!on) {
      _hands?.close();
    } else if (_ready) {
      unawaited(_hands?.open(widget.camera.take));
    }
  }

  Future<void> _take() => _work(() async {
    final photo = await widget.camera.take();
    if (!mounted) return photo.dispose();
    widget.onShot(photo);
  });

  Future<void> _switch() => _work(() async {
    final finder = await widget.camera.switchCamera();
    if (mounted) setState(() => _finder = finder);
  });

  Future<void> _work(Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _missed = false;
    });
    try {
      await work();
    } on Object catch (error) {
      debugPrint('could not use the camera: $error');
      if (mounted) setState(() => _missed = true);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (_hidden) _release();
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), hands = _hands;
    return Scaffold(
      body: SafeArea(
        child: _unavailable
            ? _Unavailable(onRetry: _open, onBack: () => widget.onShot(null))
            : hands == null
            ? _body(strings)
            : Column(
                children: [
                  Expanded(
                    child: ListenableBuilder(
                      listenable: hands,
                      builder: (context, _) => _body(strings, hands.hasAnswer ? hands : null),
                    ),
                  ),
                  HandsFreeBar(hands: hands, settings: widget.settings, onToggle: _toggleHandsFree),
                ],
              ),
      ),
    );
  }

  /// [answered] は、声で聞いた答えがあるとき。
  Widget _body(Strings strings, [HandsFree? answered]) => Builder(
    builder: (context) {
      final wide = MediaQuery.orientationOf(context) == Orientation.landscape;
      final controls = [
        IconButton.filledTonal(
          tooltip: strings.back,
          constraints: const BoxConstraints.tightFor(width: 56, height: 56),
          onPressed: () => widget.onShot(null),
          icon: const Icon(Icons.arrow_back),
        ),
        _ShutterButton(label: strings.takePhoto, busy: _busy || !_ready, onPressed: _take),
        if (widget.camera.canSwitch)
          IconButton.filledTonal(
            tooltip: strings.switchCamera,
            constraints: const BoxConstraints.tightFor(width: 56, height: 56),
            onPressed: _busy || !_ready ? null : _switch,
            icon: const Icon(Icons.cameraswitch_outlined),
          )
        else
          const SizedBox(width: 56, height: 56),
      ];
      return Flex(
        direction: wide ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 2,
            child: _finderView(strings, wide: wide, guide: answered == null),
          ),
          if (answered != null) Expanded(flex: 3, child: _answerView(answered)),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: wide ? 4 : 16),
            child: Flex(
              direction: wide ? Axis.vertical : Axis.horizontal,
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: controls,
            ),
          ),
        ],
      );
    },
  );

  Widget _answerView(HandsFree hands) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
    child: AnswerCard(
      asked: hands.asked,
      byVoice: true,
      picture: hands.picture,
      answer: hands.answer,
      language: widget.settings.language,
      busy: hands.answering,
      error: switch (hands.error) {
        null => null,
        final error => askErrorMessage(Strings.of(context), error, alone: true),
      },
      reader: hands.reader,
    ),
  );

  Widget _finderView(Strings strings, {required bool wide, required bool guide}) {
    final finder = _finder;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ColoredBox(
            color: Colors.black,
            child: !_ready
                ? const Center(child: CircularProgressIndicator())
                : finder == null
                ? const Center(child: Icon(Icons.photo_camera_outlined, size: 64))
                : lk.VideoTrackRenderer(finder, fit: lk.VideoViewFit.contain),
          ),
        ),
        if (guide || _missed)
          Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, wide ? 12 : 0),
            child: Column(
              spacing: 8,
              children: [
                Text(
                  _missed ? strings.photoMissed : strings.photoGuide,
                  textAlign: TextAlign.center,
                  style: _missed ? TextStyle(color: liveColorOn(Brightness.dark)) : null,
                ),
                if (widget.settings.scenes.isNotEmpty) _ScenePicker(settings: widget.settings),
              ],
            ),
          ),
      ],
    );
  }
}

/// 手袋をしたままでも押せる、大きなシャッター。
class _ShutterButton extends StatelessWidget {
  const _ShutterButton({required this.label, required this.busy, required this.onPressed});

  final String label;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    child: Semantics(
      button: true,
      enabled: !busy, // 名前は Tooltip が付ける。ここでも付けると、2回読み上げられる
      excludeSemantics: true,
      onTap: busy ? null : onPressed,
      child: Material(
        color: busy ? Colors.white38 : Colors.white,
        shape: const CircleBorder(side: BorderSide(color: Colors.white54, width: 6)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : onPressed,
          child: const SizedBox.square(
            dimension: 88,
            child: Icon(Icons.photo_camera, size: 36, color: Colors.black87),
          ),
        ),
      ),
    ),
  );
}

/// 作業の場面。AIは、その場面の用語で答える。
class _ScenePicker extends StatelessWidget {
  const _ScenePicker({required this.settings});

  final Settings settings;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), locale = Localizations.localeOf(context);
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => MenuAnchor(
        menuChildren: [
          for (final (id, name) in [
            (null, strings.sceneNone),
            for (final scene in settings.scenes) (scene.id, scene.name(locale)),
          ])
            MenuItemButton(
              leadingIcon: Icon(settings.scene == id ? Icons.check : null),
              onPressed: () => unawaited(settings.setScene(id)),
              child: Text(name),
            ),
        ],
        builder: (context, menu, _) => ActionChip(
          avatar: const Icon(Icons.work_outline),
          label: Text(
            settings.scenes.where((s) => s.id == settings.scene).firstOrNull?.name(locale) ??
                strings.chooseScene,
          ),
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
        ),
      ),
    );
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({required this.onRetry, required this.onBack});

  final VoidCallback onRetry;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              Text(strings.cameraUnavailable, style: text.titleLarge, textAlign: TextAlign.center),
              Text(strings.cameraUnavailableHint, textAlign: TextAlign.center),
              FilledButton(onPressed: onRetry, child: Text(strings.retry)),
              if (!kIsWeb)
                OutlinedButton(onPressed: openAppSettings, child: Text(strings.openSettings)),
              TextButton(onPressed: onBack, child: Text(strings.back)),
            ],
          ),
        ),
      ),
    );
  }
}
