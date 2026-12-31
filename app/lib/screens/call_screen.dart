import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show RTCVideoRenderer;
import 'package:livekit_client/livekit_client.dart' show VideoTrack, VideoTrackRenderer;
import 'package:livekit_client/livekit_client.dart'
    as lk
    show AdaptiveStreamPixelDensity, VideoViewFit;
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart' show openAppSettings;

import '../call/audio_policy.dart';
import '../call/call_controller.dart';
import '../core/api_client.dart';
import '../core/languages.dart';
import '../core/server_link.dart';
import '../core/settings.dart';
import '../devices/background.dart';
import '../devices/devices.dart';
import '../devices/hold.dart';
import '../devices/phone.dart';
import '../devices/phone_alerts.dart';
import '../devices/preview_display.dart';
import '../l10n/strings.dart';
import 'ask_sheet.dart';
import 'call_context.dart';
import 'caption_panel.dart';
import 'errors.dart';
import 'fit_text.dart';
import 'history_screen.dart';
import 'link_frame.dart';
import 'notice_bar.dart';
import 'retention.dart';
import 'screen_awake.dart';
import 'theme.dart';

/// 配信と視聴の通話画面。
class CallScreen extends StatefulWidget {
  const CallScreen.broadcast({super.key, required this.settings}) : broadcast = null;

  const CallScreen.watch({super.key, required this.settings, required Broadcast this.broadcast});

  final Settings settings;

  /// 視聴する配信。配信者として開いたときはnull。
  final Broadcast? broadcast;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> with ReloadWhenOnline {
  late final _preview = widget.settings.showCompactPreview ? PreviewDisplay() : null;
  late CallController _call = _newCall();
  CallController _newCall() => CallController(
    api: widget.settings.api,
    link: link,
    me: widget.settings.userId!,
    language: widget.settings.language,
    // 外部機器に対応するときは、ここで使う部品を選ぶ
    devices: CallDevices(
      camera: PhoneCamera(),
      microphone: PhoneMicrophone(),
      speaker: PhoneSpeaker(),
      alerts: _alerts,
      displays: [?_preview],
    ),
    pushToTalk: widget.settings.pushToTalk,
    holdMicWhilePlaying: widget.settings.holdMicWhilePlaying,
    broadcastId: widget.broadcast?.id,
  )..addListener(_onCallChanged);
  final _alerts = PhoneAlerts();
  bool _denied = false;
  ModalRoute<void>? _askRoute;

  @override
  ServerLink get link => widget.settings.link;

  /// 圏外のために通話が終わった後、つながるようになったことを知らせる。
  @override
  void reload() {
    if (_call.endReason == EndReason.connectionLost) _alerts.back();
  }

  final _background = BackgroundCall();
  late final StreamSubscription<bool> _holds;
  late final _lifecycle = AppLifecycleListener(
    onHide: () => unawaited(_call.pauseCamera(_background.stopsCamera)),
    onShow: () => unawaited(_call.pauseCamera(false)),
  );

  /// この配信で残すもの。最初は設定に合わせ、ここでの変更は今回だけに使う。
  late Retention _retention = widget.settings.retention;

  /// 作業の背景。場面だけは、次の配信のために覚えておく。
  CallContext? _picked;
  CallContext get _about => _picked ?? CallContext(scene: widget.settings.scene);

  @override
  void initState() {
    super.initState();
    unawaited(keepScreenOn(true));
    _lifecycle;
    _holds = watchHold().listen((onHold) => _call.setOnHold(onHold));
    unawaited(_prepare());
    // 起動したときに通信できなかった場合に備え、選べる場面を取り直す
    if (_call.isBroadcaster) unawaited(widget.settings.refreshServerInfo());
  }

  @override
  void dispose() {
    unawaited(keepScreenOn(false));
    unawaited(_background.stop());
    _lifecycle.dispose();
    unawaited(_holds.cancel());
    link.use = LinkUse.none;
    _call.dispose();
    _preview?.dispose();
    super.dispose();
  }

  void _onCallChanged() {
    link.use = _inCall ? LinkUse.calling : LinkUse.none;
    _closeAskWhenEnded();
    _keepInBackground();
  }

  bool get _inCall =>
      !_denied &&
      switch (_call.phase) {
        CallPhase.waiting || CallPhase.talking || CallPhase.reconnecting => true,
        _ => false,
      };

  /// つながらなかった通話を、同じ画面でやり直す。配信する側は、始める前の確認に戻る。
  Future<void> _again() async {
    final before = _call;
    setState(() => _call = _newCall());
    // 前の通話が手放す前に開くと、カメラやマイクを使えない
    await before.closed.timeout(const Duration(seconds: 5), onTimeout: () {});
    before.dispose();
    if (mounted) await _prepare();
  }

  /// 通話をつないでいる間は、画面を消しても続くようにする。
  void _keepInBackground() {
    switch (_call.phase) {
      case CallPhase.connecting || CallPhase.waiting || CallPhase.talking || CallPhase.reconnecting:
        final strings = Strings.of(context);
        unawaited(
          _background.start(
            camera: _call.isBroadcaster,
            title: strings.inCall,
            text: strings.inCallHint,
          ),
        );
      case CallPhase.ended:
        unawaited(_background.stop());
      default:
    }
  }

  Future<void> _prepare() async {
    setState(() => _denied = false);
    final granted = await requestPhonePermissions(camera: _call.isBroadcaster);
    if (!mounted) return;
    if (!granted) return setState(() => _denied = true);
    await _call.prepare();
  }

  Future<void> _confirmHangUp() async {
    final strings = Strings.of(context);
    if (_call.isBroadcaster && _call.phase == CallPhase.talking) {
      final end = await showDialog<bool>(
        context: context,
        builder: (context) => Theme(
          data: appTheme(Brightness.dark),
          child: AlertDialog(
            title: Text(strings.endBroadcastTitle),
            content: Text(strings.endBroadcastBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.keepGoing),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: _hangUpColor,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(context, true),
                child: Text(strings.hangUp),
              ),
            ],
          ),
        ),
      );
      if (end != true || !mounted) return;
    }
    await _call.hangUp();
  }

  /// [context] は、通話画面の暗い配色の中のもの。
  void _ask(BuildContext context) => unawaited(
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      // 画像を指で動かすときに、閉じてしまわないようにする
      enableDrag: false,
      builder: (context) {
        _askRoute = ModalRoute.of(context);
        return FractionallySizedBox(
          heightFactor: 0.95,
          child: AskSheet(
            link: link,
            capture: _call.captureVideo,
            ask: _call.ask,
            language: _call.language,
          ),
        );
      },
    ).whenComplete(() => _askRoute = null),
  );

  /// 通話が終わったら、質問の画面も閉じて、終わった理由を見せる。
  void _closeAskWhenEnded() {
    final route = _askRoute;
    if (_call.phase != CallPhase.ended || route == null || !route.isActive) return;
    _askRoute = null;
    route.navigator?.removeRoute(route);
  }

  void _leave() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) => Theme(
    // 映像が見やすいよう、通話中はいつも暗い配色にする
    data: appTheme(Brightness.dark),
    child: ListenableBuilder(
      listenable: Listenable.merge([_call, widget.settings, link]),
      builder: (context, _) {
        final phase = _call.phase;
        return PopScope(
          canPop: !_inCall,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_confirmHangUp());
          },
          child: Scaffold(
            body: SafeArea(
              child: _denied
                  ? _unavailable(context)
                  : switch (phase) {
                      CallPhase.preparing => const Center(child: CircularProgressIndicator()),
                      CallPhase.deviceUnavailable => _unavailable(context),
                      CallPhase.preview => _previewBody(context),
                      CallPhase.connecting => _Message(
                        title: Strings.of(context).connecting,
                        busy: true,
                      ),
                      CallPhase.ended => _ended(context),
                      _ => CallBody(
                        call: _call,
                        preview: _preview,
                        broadcasterName: widget.broadcast?.broadcasterName,
                        onHangUp: _confirmHangUp,
                        onAsk: _ask,
                      ),
                    },
            ),
          ),
        );
      },
    ),
  );

  Widget _unavailable(BuildContext context) {
    final strings = Strings.of(context);
    return _Message(
      title: strings.deviceUnavailable,
      body: strings.deviceUnavailableHint,
      actions: [
        FilledButton(onPressed: _prepare, child: Text(strings.retry)),
        if (!kIsWeb) OutlinedButton(onPressed: openAppSettings, child: Text(strings.openSettings)),
        TextButton(onPressed: _leave, child: Text(strings.back)),
      ],
    );
  }

  Widget _ended(BuildContext context) {
    final reason = _call.endReason!;
    return CallEnded(
      reason: reason,
      captions: _call.captions.items.isEmpty ? null : CaptionPanel(call: _call),
      inHistory: _call.isInHistory,
      onRetry: _again,
      onHistory: () => Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => HistoryScreen(settings: widget.settings)),
      ),
      onBack: () {
        if (reason != EndReason.signInRequired) return _leave();
        signInAgain(context, widget.settings);
      },
    );
  }

  Widget _previewBody(BuildContext context) {
    final strings = Strings.of(context);
    return Column(
      children: [
        Expanded(
          child: _Video(track: _call.localVideo, taken: _call.isCameraTaken),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: CallContextTile(
            scenes: widget.settings.scenes,
            value: _about,
            onChanged: (value) {
              setState(() => _picked = value);
              unawaited(widget.settings.setScene(value.scene));
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: RetentionChips(
            retention: _retention,
            recordingAvailable: widget.settings.recordingAvailable,
            onChanged: (value) => setState(() => _retention = value),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            spacing: 12,
            children: [
              IconButton.filledTonal(
                tooltip: strings.back,
                constraints: const BoxConstraints.tightFor(width: 56, height: 56),
                onPressed: _leave,
                icon: const Icon(Icons.arrow_back),
              ),
              IconButton.filledTonal(
                tooltip: strings.switchCamera,
                constraints: const BoxConstraints.tightFor(width: 56, height: 56),
                onPressed: _call.switchCamera,
                icon: const Icon(Icons.cameraswitch_outlined),
              ),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: liveColor,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => _call.start(
                    retention: _retention,
                    portrait: MediaQuery.orientationOf(context) == Orientation.portrait,
                    about: _about,
                  ),
                  child: Text(strings.beginBroadcast, textAlign: TextAlign.center),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 通話を終えるボタンの色。
const _hangUpColor = Color(0xFFB3261E);

/// 通話が終わった理由と、次にできること。
class CallEnded extends StatelessWidget {
  const CallEnded({
    super.key,
    required this.reason,
    this.captions,
    required this.inHistory,
    required this.onRetry,
    required this.onHistory,
    required this.onBack,
  });

  final EndReason reason;

  /// それまでの字幕。自分で終えていないときは、聞きかけの話を読み返せるように出す。
  final Widget? captions;

  /// 録画か字幕を、履歴で見られる。
  final bool inHistory;
  final VoidCallback onRetry;
  final VoidCallback onHistory;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    final (title, hint, canRetry) = switch (reason) {
      EndReason.hungUp => (strings.endedHungUp, null, false),
      EndReason.broadcastEnded => (strings.endedBroadcast, null, false),
      EndReason.busy => (strings.endedBusy, null, false),
      EndReason.translationFull => (strings.endedFull, strings.endedFullHint, true),
      EndReason.openedElsewhere => (strings.endedElsewhere, null, false),
      EndReason.connectionLost => (strings.endedLost, strings.endedLostHint, true),
      EndReason.signInRequired => (strings.endedSignIn, null, false),
      EndReason.recordingUnavailable => (strings.endedNoStorage, null, true),
    };
    final captions = reason == EndReason.hungUp || reason == EndReason.signInRequired
        ? null
        : this.captions;
    return _Message(
      title: title,
      body: hint ?? (inHistory ? strings.endedKept : null),
      below: captions,
      actions: [
        if (canRetry) ...[
          FilledButton(onPressed: onRetry, child: Text(strings.retry)),
          OutlinedButton(onPressed: onBack, child: Text(strings.back)),
        ] else ...[
          FilledButton(onPressed: onBack, child: Text(strings.back)),
          if (inHistory) OutlinedButton(onPressed: onHistory, child: Text(strings.openHistory)),
        ],
      ],
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.title,
    this.body,
    this.actions = const [],
    this.busy = false,
    this.below,
  });

  final String title;
  final String? body;
  final List<Widget> actions;
  final bool busy;

  /// 知らせの下か、横長の画面では右に置くもの。
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final below = this.below;
    final message = Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(below == null ? 32 : 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              if (busy) const Center(child: CircularProgressIndicator()),
              Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (body != null) Text(body!, textAlign: TextAlign.center),
              ...actions,
            ],
          ),
        ),
      ),
    );
    if (below == null) return message;
    return LayoutBuilder(
      builder: (context, screen) => Flex(
        direction: screen.maxWidth > screen.maxHeight ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: message),
          Expanded(
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              child: below,
            ),
          ),
        ],
      ),
    );
  }
}

class _Video extends StatelessWidget {
  const _Video({
    required this.track,
    this.zoomable = false,
    this.onHold = false,
    this.taken = false,
    this.detailed = false,
    this.onShape,
  });

  final VideoTrack? track;
  final bool zoomable;

  /// 相手が電話などに出ているために、映像が届いていない。
  final bool onHold;

  /// 自分のカメラを、ほかのアプリが使っている。
  final bool taken;

  /// 画面が小さくても、細かい映像を受け取る。
  final bool detailed;

  /// 映像の縦横比（幅÷高さ）が分かったとき。
  final ValueChanged<double>? onShape;

  @override
  Widget build(BuildContext context) {
    final track = this.track;
    if (track == null) {
      final strings = Strings.of(context);
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              taken
                  ? strings.cameraTaken
                  : onHold
                  ? strings.peerOnHold
                  : strings.cameraOff,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }
    final video = _TrackView(
      key: ValueKey(track.sid ?? track.hashCode),
      track: track,
      detailed: detailed,
      onShape: onShape,
    );
    return ColoredBox(
      color: Colors.black,
      child: SizedBox.expand(
        // 支援者は、細かい所を指で拡大して見られる
        child: zoomable ? InteractiveViewer(maxScale: 5, child: video) : video,
      ),
    );
  }
}

/// 1本の映像。届いている映像の縦横比を伝える。
class _TrackView extends StatefulWidget {
  const _TrackView({super.key, required this.track, required this.detailed, this.onShape});

  final VideoTrack track;
  final bool detailed;
  final ValueChanged<double>? onShape;

  @override
  State<_TrackView> createState() => _TrackViewState();
}

class _TrackViewState extends State<_TrackView> {
  final _renderer = RTCVideoRenderer();
  late final Future<void> _ready = _renderer.initialize();

  @override
  void initState() {
    super.initState();
    _renderer.addListener(_onShape);
  }

  @override
  void dispose() {
    _renderer.removeListener(_onShape);
    unawaited(_ready.then((_) => _renderer.dispose()));
    super.dispose();
  }

  /// 送る側が伝える大きさは、スマートフォンの向きを含まないので、届いた映像で判断する。
  void _onShape() {
    final value = _renderer.value;
    if (value.width > 0 && value.height > 0) widget.onShape?.call(value.aspectRatio);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _ready,
    builder: (context, ready) => ready.connectionState != ConnectionState.done
        ? const SizedBox.shrink()
        : VideoTrackRenderer(
            widget.track,
            cachedRenderer: _renderer,
            fit: lk.VideoViewFit.contain,
            adaptiveStreamPixelDensity: widget.detailed
                ? const lk.AdaptiveStreamPixelDensity.fixed(3)
                : lk.AdaptiveStreamPixelDensity.auto,
          ),
  );
}

/// 通話中の画面。支援者を待っている間と、つなぎ直している間も含む。
class CallBody extends StatefulWidget {
  const CallBody({
    super.key,
    required this.call,
    required this.preview,
    required this.broadcasterName,
    required this.onHangUp,
    required this.onAsk,
  });

  final CallController call;
  final PreviewDisplay? preview;
  final String? broadcasterName;
  final VoidCallback onHangUp;
  final ValueChanged<BuildContext> onAsk;

  @override
  State<CallBody> createState() => _CallBodyState();
}

class _CallBodyState extends State<CallBody> {
  /// 映像の縦横比。映像が止まっている間も、画面が動かないように覚えておく。
  double? _shape;

  /// 縦長の画面での、映像の高さ。横長の映像では、上下の黒い余白を減らして字幕を広くする。
  double _videoHeight(BoxConstraints screen) {
    final most = screen.maxHeight * 0.45, shape = _shape;
    return shape == null ? most : (screen.maxWidth / shape).clamp(screen.maxHeight * 0.3, most);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final CallBody(:call, :preview, :broadcasterName, :onHangUp, :onAsk) = widget;
      final video = Stack(
        fit: StackFit.expand,
        children: [
          _Video(
            track: call.isBroadcaster ? call.localVideo : call.remoteVideo,
            zoomable: !call.isBroadcaster,
            onHold: !call.isBroadcaster && call.isPeerOnHold,
            taken: call.isCameraTaken,
            // 届く映像は表示の大きさに合わせて粗くなり、AIが文字を読み違える
            detailed: call.canAsk,
            onShape: (shape) {
              if (mounted && shape != _shape) setState(() => _shape = shape);
            },
          ),
          if (call.isVideoFrozen && call.remoteVideo != null) const _VideoFrozen(),
          if (preview != null)
            PositionedDirectional(end: 12, top: 12, child: _CompactPreview(display: preview)),
          if (call.wasAsked)
            const Positioned(left: 12, right: 12, bottom: 12, child: _PictureSent()),
        ],
      );
      final short = constraints.maxHeight < 400;
      final hasCaptions = call.captions.items.isNotEmpty;
      // 話せないことは、文字が大きくて場所が足りないときも、必ず見えるようにする
      final notice = callNotice(context, call);
      Widget panel({double? videoHeight}) => CustomMultiChildLayout(
        delegate: _CallLayout(videoHeight, cannotTalk: notice != null),
        children: [
          LayoutId(
            id: _Part.top,
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                children: [
                  if (videoHeight != null) ?notice,
                  _Header(call: call, broadcasterName: broadcasterName, short: short),
                ],
              ),
            ),
          ),
          if (videoHeight != null) LayoutId(id: _Part.video, child: video),
          LayoutId(
            id: _Part.captions,
            child: call.phase == CallPhase.waiting && !(call.isPeerLost && hasCaptions)
                ? _Waiting(isBroadcaster: call.isBroadcaster)
                : CaptionPanel(call: call),
          ),
          LayoutId(
            id: _Part.controls,
            child: SingleChildScrollView(
              primary: false,
              child: _Controls(call: call, short: short, onHangUp: onHangUp, onAsk: onAsk),
            ),
          ),
        ],
      );
      if (constraints.maxWidth <= constraints.maxHeight) {
        return panel(videoHeight: _videoHeight(constraints));
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Column(
              children: [
                if (notice != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: constraints.maxHeight * 0.5),
                    child: SingleChildScrollView(primary: false, child: notice),
                  ),
                Expanded(child: video),
              ],
            ),
          ),
          SizedBox(width: (constraints.maxWidth * 0.36).clamp(320, 520), child: panel()),
        ],
      );
    },
  );
}

enum _Part { top, video, captions, controls }

/// 上から、相手や翻訳の状態、映像、字幕、操作のボタンを並べる。
///
/// 狭い画面や大きな文字でも、ボタンは必ず見えるようにし、残りをほかで分ける。
class _CallLayout extends MultiChildLayoutDelegate {
  _CallLayout(this.videoHeight, {required this.cannotTalk});

  /// 新しい訳が、映像に押されて隠れないようにする高さ。映像を左に置くときは、訳の2行分だけ。
  static const _captionsHeight = 170.0, _twoLines = 96.0;

  /// 映像に使いたい高さ。横長の画面では、映像を左に置くのでnull。
  final double? videoHeight;

  /// 保留や圏外のために話せないか。映像も会話も止まっているので、上の知らせに場所を多く渡す。
  final bool cannotTalk;

  @override
  void performLayout(Size size) {
    double place(_Part part, double y, {double? height, double most = double.infinity}) {
      final placed = layoutChild(
        part,
        BoxConstraints(
          minWidth: size.width,
          maxWidth: size.width,
          minHeight: height ?? 0,
          maxHeight: height ?? most,
        ),
      );
      positionChild(part, Offset(0, y));
      return y + placed.height;
    }

    final rest = size.height - place(_Part.controls, 0, most: size.height * 0.7);
    positionChild(_Part.controls, Offset(0, rest));
    final wanted = videoHeight;
    final most = wanted == null
        ? max(rest * 0.4, rest - _twoLines)
        : rest * (cannotTalk ? 0.6 : 0.5);
    var y = place(_Part.top, 0, most: most);
    if (wanted != null) {
      final left = rest - y;
      y = place(_Part.video, y, height: max(left * 0.45, min(wanted, left - _captionsHeight)));
    }
    place(_Part.captions, y, height: rest - y);
  }

  @override
  bool shouldRelayout(_CallLayout old) =>
      old.videoHeight != videoHeight || old.cannotTalk != cannotTalk;
}

class _Header extends StatelessWidget {
  const _Header({required this.call, required this.broadcasterName, required this.short});

  final CallController call;
  final String? broadcasterName;

  /// 高さの足りない画面か。録画していることが隠れないよう、余白を減らす。
  final bool short;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context);
    final peer = call.peers.firstOrNull;
    // 名前は長ければ省く。状態の知らせは、長い言語でも最後まで読めるようにする
    final (title, isName) = switch (call.phase) {
      CallPhase.reconnecting => (strings.reconnecting, false),
      // 相手が抜けると、そうと知らされる少し前に、一覧から消える
      CallPhase.talking when peer != null => (peer.name, true),
      _ when call.isBroadcaster => (strings.waitingForSupporter, false),
      _ => (broadcasterName ?? strings.waitingForBroadcaster, broadcasterName != null),
    };
    // 自分が切れている間は、訳されていない
    final (label, active) = switch (call.isCutOff ? TranslationStatus.none : call.translation) {
      TranslationStatus.none => (null, false),
      TranslationStatus.sameLanguage => (strings.sameLanguage, false),
      TranslationStatus.preparing => (strings.translationPreparing, false),
      TranslationStatus.on => (
        '${strings.translationOn}  ${languageName(call.language)} ⇄ '
            '${call.peers.map((p) => languageName(p.attributes['language'])).toSet().join(' / ')}',
        true,
      ),
      TranslationStatus.off => (strings.translationOff, false),
      TranslationStatus.stopped => (strings.translationStopped, false),
    };
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: short ? 4 : 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: short ? 0 : 2,
        children: [
          Row(
            spacing: 8,
            children: [
              // 大きな文字でも、相手の名前の場所を残す
              if (call.isBroadcaster)
                MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: const _LiveBadge()),
              Expanded(
                child: isName
                    ? Text(
                        title,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      )
                    : FitText(title, style: theme.textTheme.titleSmall),
              ),
              if (peer != null && peer.isMuted)
                Icon(Icons.mic_off, size: 20, semanticLabel: strings.micOff)
              else if (peer != null && peer.isSpeaking)
                Icon(
                  Icons.graphic_eq,
                  size: 20,
                  color: theme.colorScheme.primary,
                  semanticLabel: strings.peerSpeaking,
                ),
              if (call.talkingSince case final since?)
                MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.3,
                  child: _Elapsed(since: since),
                ),
            ],
          ),
          // 場所が足りないと下の行から隠れるので、録画していることを先に書く
          _RecordLine(call: call),
          if (label != null)
            Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: active ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          if (active && call.isFakeTranslation)
            Text(
              strings.fakeTranslation,
              style: theme.textTheme.bodySmall?.copyWith(color: liveColorOn(Brightness.dark)),
            ),
        ],
      ),
    );
  }
}

/// 支援者がAIに画像を送ったことの知らせ。映像が動かないように、映像の上に重ねて出す。
class _PictureSent extends StatelessWidget {
  const _PictureSent();

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.bottomCenter,
    child: Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          Strings.of(context).pictureSentToAi,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: liveColorOn(Brightness.dark)),
        ),
      ),
    ),
  );
}

/// 止まった映像を、いまの様子だと思わせないための知らせ。
class _VideoFrozen extends StatelessWidget {
  const _VideoFrozen();

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ColoredBox(
      color: Colors.black45,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Semantics(
            liveRegion: true,
            // 映像の文字や目盛りと重なっても読めるように、下地を付ける
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black87,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  const Icon(Icons.pause_circle_outline, color: Colors.white),
                  Flexible(
                    child: Text(
                      Strings.of(context).videoFrozen,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// 話しても相手に届かないことの知らせ。届くならnull。
///
/// 自分の通信が切れると、ほかのことは分からない。いちばん先に知らせる。
NoticeBar? callNotice(BuildContext context, CallController call) {
  final strings = Strings.of(context), scheme = Theme.of(context).colorScheme;
  NoticeBar held(String title, List<String> hints) => NoticeBar(
    icon: Icons.phone_paused,
    title: title,
    hint: hints.join('\n'),
    background: scheme.tertiary,
    foreground: scheme.onTertiary,
  );
  if (call.isCutOff) {
    // サーバーには届くのに、通話だけが切れているときは、圏外とは書かない
    return call.link.offline
        ? NoticeBar.offline(title: strings.offline, hint: strings.offlineCallHint)
        : NoticeBar.offline(icon: Icons.sync_problem, title: strings.offlineCallHint);
  }
  if (call.isOnHold) return held(strings.onHold, [strings.onHoldHint]);
  if (call.isPeerOnHold) {
    // 配信する側がiPhoneだと、電話の間にアプリが止められ、しばらくすると配信が終わる
    return held(strings.peerOnHold, [
      strings.peerOnHoldHint,
      if (!call.isBroadcaster) strings.holdMayEnd,
    ]);
  }
  if (call.isPeerLost) {
    return NoticeBar.offline(title: strings.peerOffline, hint: strings.peerOfflineHint);
  }
  return null;
}

/// 録画と字幕の保存の状態。残さない配信では何も出さない。
class _RecordLine extends StatelessWidget {
  const _RecordLine({required this.call});

  final CallController call;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context);
    final recording = call.recording;
    final color = switch (recording) {
      RecordingStatus.on => liveColorOn(Brightness.dark),
      RecordingStatus.failed => theme.colorScheme.error,
      _ => theme.colorScheme.onSurfaceVariant,
    };
    final text = switch (recording) {
      RecordingStatus.none => null,
      RecordingStatus.waiting => strings.recordingWaiting,
      RecordingStatus.starting => strings.recordingStarting,
      RecordingStatus.on => strings.recordingOn,
      RecordingStatus.failed => strings.recordingFailed,
    };
    // 同じ言語どうしでは翻訳しないので、字幕も作られない
    final captions = call.keepsCaptions && call.translation != TranslationStatus.sameLanguage;
    if (text == null && !captions) return const SizedBox.shrink();
    return Wrap(
      spacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (text != null)
          Text.rich(
            TextSpan(
              children: [
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(end: 4),
                    child: Icon(
                      recording == RecordingStatus.failed
                          ? Icons.error_outline
                          : Icons.fiber_manual_record,
                      size: 14,
                      color: color,
                    ),
                  ),
                ),
                TextSpan(text: text),
              ],
            ),
            style: theme.textTheme.bodyMedium?.copyWith(color: color),
          ),
        if (captions)
          Text(
            strings.captionsKept,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
      ],
    );
  }
}

class _LiveBadge extends StatelessWidget {
  const _LiveBadge();

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(maxWidth: 104),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: liveColor, borderRadius: BorderRadius.circular(6)),
    // 途中で切ると意味が変わるので、長い言語では縮める
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        Strings.of(context).liveNow,
        maxLines: 1,
        style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
      ),
    ),
  );
}

class _Elapsed extends StatefulWidget {
  const _Elapsed({required this.since});

  final DateTime since;

  @override
  State<_Elapsed> createState() => _ElapsedState();
}

class _ElapsedState extends State<_Elapsed> {
  late final _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = DateTime.now().difference(widget.since).inSeconds;
    String two(int n) => n.toString().padLeft(2, '0');
    final hours = seconds ~/ 3600;
    return Text(
      '${hours > 0 ? '$hours:' : ''}${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}',
      style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
    );
  }
}

class _Waiting extends StatelessWidget {
  const _Waiting({required this.isBroadcaster});

  final bool isBroadcaster;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context);
    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(24),
        child: Text(
          isBroadcaster ? strings.waitingForSupporterHint : strings.waitingForBroadcaster,
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

/// 外部の小型ディスプレイに送る内容の確認用。
class _CompactPreview extends StatelessWidget {
  const _CompactPreview({required this.display});

  final PreviewDisplay display;

  @override
  Widget build(BuildContext context) => Container(
    width: 200,
    height: 104,
    padding: const EdgeInsets.all(8),
    decoration: BoxDecoration(
      color: Colors.black,
      border: Border.all(color: const Color(0xFF3E5C50)),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          Strings.of(context).compactPreview,
          style: const TextStyle(fontSize: 10, color: Color(0xFF8FA89D)),
        ),
        Expanded(
          child: ValueListenableBuilder(
            valueListenable: display,
            builder: (context, lines, _) => Text(
              lines.join('\n'),
              softWrap: false,
              overflow: TextOverflow.clip,
              style: const TextStyle(fontSize: 11, height: 1.5, color: Color(0xFF7DF0B0)),
            ),
          ),
        ),
      ],
    ),
  );
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.call,
    required this.short,
    required this.onHangUp,
    required this.onAsk,
  });

  final CallController call;

  /// 高さが足りない画面。「押して話す」のボタンと重なる説明を省く。
  final bool short;
  final VoidCallback onHangUp;
  final ValueChanged<BuildContext> onAsk;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), scheme = Theme.of(context).colorScheme;
    final translation = call.translation;
    final canTranslate =
        translation != TranslationStatus.none && translation != TranslationStatus.sameLanguage;
    final translating = translation != TranslationStatus.off;
    final mic = call.mic;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Column(
        spacing: 10,
        children: [
          // 訳されない間は、話すと訳されるとは書かない。マイクを切っていることは、いつも知らせる
          if ((translation == TranslationStatus.on || mic == MicState.muted) &&
              callNotice(context, call) == null &&
              (!short || !call.pushToTalk || call.shouldSpeakAgain))
            MicStatus(mic: mic, heard: call.isHeard, again: call.shouldSpeakAgain),
          if (call.pushToTalk) _TalkButton(call: call),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!call.pushToTalk)
                _RoundButton(
                  icon: switch (mic) {
                    MicState.muted => Icons.mic_off,
                    MicState.held => Icons.mic_none,
                    _ => Icons.mic,
                  },
                  label: switch (mic) {
                    MicState.muted => strings.micOff,
                    MicState.held => strings.micHeld,
                    _ => strings.micOn,
                  },
                  background: mic == MicState.open
                      ? scheme.primary
                      : scheme.surfaceContainerHighest,
                  foreground: mic == MicState.open ? scheme.onPrimary : scheme.onSurface,
                  onTap: mic == MicState.held ? call.interrupt : call.toggleMute,
                ),
              if (canTranslate)
                _RoundButton(
                  icon: Icons.translate,
                  label: strings.translationToggle,
                  background: translating ? scheme.primary : scheme.surfaceContainerHighest,
                  foreground: translating ? scheme.onPrimary : scheme.onSurface,
                  toggled: translating,
                  onTap: () => call.setTranslation(!translating),
                ),
              if (call.isBroadcaster && call.devices.camera.canSwitch)
                _RoundButton(
                  icon: Icons.cameraswitch_outlined,
                  label: strings.switchCamera,
                  background: scheme.surfaceContainerHighest,
                  foreground: scheme.onSurface,
                  onTap: call.switchCamera,
                ),
              if (call.canAsk)
                _RoundButton(
                  icon: Icons.image_search,
                  label: strings.askAi,
                  background: scheme.surfaceContainerHighest,
                  foreground: scheme.onSurface,
                  onTap: () => onAsk(context),
                ),
              _RoundButton(
                icon: Icons.call_end,
                label: strings.hangUp,
                background: _hangUpColor,
                foreground: Colors.white,
                onTap: onHangUp,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// いま話したら相手に伝わるか。画面を見れば、話してよいかがいつでも分かるようにする。
class MicStatus extends StatelessWidget {
  const MicStatus({super.key, required this.mic, required this.heard, required this.again});

  final MicState mic;
  final bool heard;
  final bool again;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context), scheme = theme.colorScheme;
    final (icon, text, color) = switch (mic) {
      _ when again && !heard => (Icons.replay, strings.speakAgain, liveColorOn(theme.brightness)),
      MicState.held => (Icons.volume_up, strings.micHeldHint, scheme.onSurface),
      MicState.muted => (Icons.mic_off, strings.micMutedHint, scheme.onSurfaceVariant),
      MicState.waitingForPress => (Icons.mic_none, strings.pressToSpeak, scheme.onSurfaceVariant),
      MicState.open when heard => (Icons.graphic_eq, strings.voiceHeard, scheme.primary),
      MicState.open => (Icons.mic_none, strings.readyToSpeak, scheme.onSurfaceVariant),
    };
    return Semantics(
      liveRegion: again,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 8,
        children: [
          Icon(icon, size: 20, color: color),
          Flexible(
            child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: color)),
          ),
        ],
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.label,
    required this.background,
    required this.foreground,
    required this.onTap,
    this.toggled,
  });

  final IconData icon;
  final String label;
  final Color background;
  final Color foreground;
  final VoidCallback onTap;
  final bool? toggled;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Semantics(
      button: true,
      toggled: toggled,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: Column(
        spacing: 6,
        children: [
          Material(
            color: background,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox.square(dimension: 60, child: Icon(icon, color: foreground, size: 28)),
            ),
          ),
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.5, // 丸いボタンの幅に収める
            child: FitText(
              label,
              style: Theme.of(context).textTheme.labelMedium,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    ),
  );
}

class _TalkButton extends StatelessWidget {
  const _TalkButton({required this.call});

  final CallController call;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), scheme = Theme.of(context).colorScheme;
    final talking = call.mic == MicState.open;
    return Semantics(
      button: true,
      label: talking ? strings.talkingNow : strings.holdToTalk,
      excludeSemantics: true,
      child: Listener(
        onPointerDown: (_) => call.pressToTalk(true),
        onPointerUp: (_) => call.pressToTalk(false),
        onPointerCancel: (_) => call.pressToTalk(false),
        child: Container(
          constraints: const BoxConstraints(minHeight: 72),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: talking ? scheme.primary : scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 10,
            children: [
              Icon(Icons.mic, color: talking ? scheme.onPrimary : scheme.onSurface),
              Flexible(
                child: Text(
                  talking ? strings.talkingNow : strings.holdToTalk,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: talking ? scheme.onPrimary : scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
