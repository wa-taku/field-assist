import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' show LocalVideoTrack, RemoteParticipant;
import 'package:material_ui/material_ui.dart';
import 'package:remote_assist/call/audio_policy.dart';
import 'package:remote_assist/call/call_controller.dart';
import 'package:remote_assist/call/caption.dart';
import 'package:remote_assist/core/languages.dart';
import 'package:remote_assist/core/server_link.dart';
import 'package:remote_assist/devices/devices.dart';
import 'package:remote_assist/l10n/delegates.dart';
import 'package:remote_assist/l10n/strings.dart';
import 'package:remote_assist/screens/call_screen.dart';
import 'package:remote_assist/screens/caption_panel.dart';
import 'package:remote_assist/screens/notice_bar.dart';
import 'package:remote_assist/screens/theme.dart';

/// 通話画面が、どの状態でも、狭い画面や大きな文字ではみ出さないことを確かめる。
void main() {
  final states = {
    '待っている': () =>
        _Call(phase: CallPhase.waiting, talking: false, translation: TranslationStatus.none),
    '話している': _Call.new,
    '見る側': () => _Call(isBroadcaster: false),
    '自分が保留中': () => _Call(isOnHold: true),
    '相手が保留中': () => _Call(isBroadcaster: false, isPeerOnHold: true),
    '押して話す': () => _Call(pushToTalk: true, mic: MicState.waitingForPress),
    'もう一度話す': () => _Call(isBroadcaster: false, shouldSpeakAgain: true),
    'つなぎ直している': () => _Call(phase: CallPhase.reconnecting),
    '圏外': () => _Call(phase: CallPhase.reconnecting, offline: true),
    '見る側が圏外': () => _Call(isBroadcaster: false, phase: CallPhase.reconnecting, offline: true),
    '相手が圏外': () => _Call(isPeerLost: true),
    '相手が圏外のまま抜けた': () => _Call(
      isBroadcaster: false,
      phase: CallPhase.waiting,
      talking: false,
      isPeerLost: true,
      translation: TranslationStatus.none,
    ),
    'AIに画像を送った': () => _Call(wasAsked: true),
  };
  for (final language in const ['ja', 'en', 'zh', 'fil', 'my', 'ar']) {
    for (final (size, scale) in [
      (const Size(320, 568), 1.0),
      (const Size(360, 640), 1.3),
      (const Size(360, 740), 2.0),
      (const Size(568, 320), 1.0),
      (const Size(740, 360), 1.3),
      (const Size(1280, 720), 1.0),
    ]) {
      testWidgets('通話中もはみ出さない $language ${size.width}x${size.height} 文字$scale倍', (tester) async {
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final failed = <String>[];
        for (final MapEntry(key: name, value: make) in states.entries) {
          final call = make();
          await tester.pumpWidget(
            MaterialApp(
              locale: screenLocale(language),
              localizationsDelegates: localizationsDelegates,
              supportedLocales: Strings.supportedLocales,
              theme: appTheme(Brightness.dark),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: Scaffold(
                body: SafeArea(
                  child: CallBody(
                    call: call,
                    preview: null,
                    broadcasterName: 'Alexandra Thompson',
                    onHangUp: () {},
                    onAsk: (_) {},
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          if (tester.takeException() case final Object error) {
            failed.add('$name: ${'$error'.split('\n').first}');
          }
          // 録画していることと、話せないことは、どの大きさでも隠れない
          final cannotTalk = call.isOnHold || call.isPeerOnHold || call.isCutOff || call.isPeerLost;
          final record = lookupStrings(screenLocale(language)).recordingOn;
          for (final (what, finder) in [
            // テストの字は実際より幅が広く、大きな文字で保留の知らせも出ると、ここでは隠れる
            if (call.talking && scale < (cannotTalk ? 1.3 : 2))
              ('録画中', find.textContaining(record)),
            if (cannotTalk) ('話せないこと', find.byType(NoticeBar)),
          ]) {
            if (!finder
                .hitTestable(at: Alignment(languages[language]!.rtl ? 0.9 : -0.9, -0.5))
                .tryEvaluate()) {
              failed.add('$name: $whatが見えない');
            }
          }
          // 訳の終わりが、映像や操作のボタンに隠れていない
          final words = find.text('Turn off the circuit breaker, then close the stop valve.');
          if (call.talking && scale < 2) {
            final last = tester.getRect(words).bottomCenter - const Offset(0, 8);
            if (!words.hitTestable(at: const Alignment(0, 0.9)).tryEvaluate()) {
              failed.add('$name: 訳が見えない $last');
            }
          }
          await tester.pumpWidget(const SizedBox());
          call.dispose();
        }
        expect(failed, isEmpty);
      });
    }
  }

  testWidgets('相手が保留中のとき、見る側にだけ、配信が終わるかもしれないと伝える', (tester) async {
    for (final isBroadcaster in [true, false]) {
      final call = _Call(isBroadcaster: isBroadcaster, isPeerOnHold: true);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ja'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          home: Scaffold(body: Builder(builder: (context) => callNotice(context, call)!)),
        ),
      );
      expect(find.text('相手は保留中です'), findsOneWidget);
      expect(find.textContaining('長引くと'), isBroadcaster ? findsNothing : findsOneWidget);
      call.dispose();
    }
  });

  testWidgets('支援者が替わったら、誰の発言かを添える', (tester) async {
    final call = _Call();
    addTearDown(call.dispose);
    Future<void> show() => tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: Scaffold(
          body: CaptionPanel(key: UniqueKey(), call: call),
        ),
      ),
    );
    await show();
    expect(find.text('いまの支援者'), findsNothing);
    call.captions.add(
      const Caption(
        id: '2',
        speaker: 'old',
        sourceLanguage: 'ja',
        language: 'en',
        source: 'はい。',
        translation: 'Yes.',
        translationFinal: true,
      ),
    );
    await show();
    expect(find.text('いまの支援者'), findsOneWidget);
    expect(find.text('前の支援者'), findsOneWidget);
  });

  testWidgets('自分の通信が切れている間は、翻訳中とも、話せば訳されるとも書かない', (tester) async {
    for (final phase in [CallPhase.talking, CallPhase.reconnecting]) {
      await tester.pumpWidget(
        MaterialApp(
          locale: const ui.Locale('ja'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          home: Scaffold(
            body: CallBody(
              call: _Call(phase: phase, offline: phase == CallPhase.reconnecting),
              preview: null,
              broadcasterName: null,
              onHangUp: () {},
              onAsk: (_) {},
            ),
          ),
        ),
      );
      final connected = phase == CallPhase.talking ? findsOneWidget : findsNothing;
      expect(find.textContaining('翻訳中'), connected);
      expect(find.byType(MicStatus), connected);
    }
  });

  testWidgets('話しても訳されない間は、訳されると書かない', (tester) async {
    Future<bool> says(TranslationStatus translation, {MicState mic = MicState.open}) async {
      final call = _Call(translation: translation, mic: mic);
      addTearDown(call.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: const ui.Locale('ja'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          home: Scaffold(
            body: CallBody(
              call: call,
              preview: null,
              broadcasterName: null,
              onHangUp: () {},
              onAsk: (_) {},
            ),
          ),
        ),
      );
      return find.byType(MicStatus).evaluate().isNotEmpty;
    }

    expect(await says(TranslationStatus.on), isTrue);
    for (final not in const [
      TranslationStatus.preparing,
      TranslationStatus.off,
      TranslationStatus.stopped,
      TranslationStatus.sameLanguage,
    ]) {
      expect(await says(not), isFalse, reason: '$not');
    }
    expect(await says(TranslationStatus.off, mic: MicState.muted), isTrue); // 声が届かないこと
  });

  testWidgets('字幕が作られない、同じ言語どうしの通話では、字幕を保存すると書かない', (tester) async {
    for (final (translation, kept) in const [
      (TranslationStatus.on, findsOneWidget),
      (TranslationStatus.off, findsOneWidget), // 翻訳を戻せば、また残る
      (TranslationStatus.sameLanguage, findsNothing),
    ]) {
      final call = _Call(translation: translation);
      addTearDown(call.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: const ui.Locale('ja'),
          localizationsDelegates: Strings.localizationsDelegates,
          supportedLocales: Strings.supportedLocales,
          home: Scaffold(
            body: CallBody(
              call: call,
              preview: null,
              broadcasterName: null,
              onHangUp: () {},
              onAsk: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('字幕を保存'), kept, reason: '$translation');
    }
  });

  testWidgets('相手が抜けたと知らされる直前に描いても、画面が壊れない', (tester) async {
    // 部品は、相手を一覧から外してから、音と映像を止め終わるまで、抜けたことを知らせない
    final call = _Call(talking: false);
    addTearDown(call.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const ui.Locale('ja'),
        localizationsDelegates: Strings.localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        home: Scaffold(
          body: CallBody(
            call: call,
            preview: null,
            broadcasterName: null,
            onHangUp: () {},
            onAsk: (_) {},
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('終了'), findsOneWidget);
  });
}

/// 指定した状態のままの通話。相手は w、前の相手は old。
class _Call extends ChangeNotifier implements CallController {
  _Call({
    this.phase = CallPhase.talking,
    this.talking = true,
    this.isBroadcaster = true,
    this.isOnHold = false,
    this.isPeerOnHold = false,
    this.isPeerLost = false,
    this.offline = false,
    this.pushToTalk = false,
    this.mic = MicState.open,
    this.shouldSpeakAgain = false,
    this.wasAsked = false,
    this.translation = TranslationStatus.on,
  });

  final bool talking;
  @override
  final CallPhase phase;
  @override
  final bool isBroadcaster;
  @override
  final bool isOnHold;
  @override
  final bool isPeerOnHold;
  @override
  final bool isPeerLost;
  final bool offline;
  @override
  late final link = _Link(offline);
  @override
  bool get isCutOff => phase == CallPhase.reconnecting;
  @override
  bool get isVideoFrozen => false;
  @override
  final bool pushToTalk;
  @override
  final MicState mic;
  @override
  final bool shouldSpeakAgain;
  @override
  final bool wasAsked;

  @override
  final CallDevices devices = CallDevices(
    camera: _Camera(),
    microphone: _Fake(),
    speaker: _Fake(),
    alerts: _Fake(),
  );

  @override
  String get me => 'me';

  @override
  String get language => 'en';

  @override
  Iterable<RemoteParticipant> get peers => [if (talking) _Peer()];

  @override
  DateTime? get talkingSince =>
      talking ? DateTime.now().subtract(const Duration(hours: 1, minutes: 23)) : null;

  @override
  final TranslationStatus translation;

  @override
  String nameOf(String identity) => identity == 'w' ? 'いまの支援者' : '前の支援者';

  @override
  bool get isFakeTranslation => true;

  @override
  RecordingStatus get recording => talking ? RecordingStatus.on : RecordingStatus.waiting;

  @override
  bool get keepsCaptions => true;

  @override
  bool get isHeard => false;

  @override
  bool get canAsk => !isBroadcaster && !isPeerOnHold;

  @override
  bool get isCameraTaken => false;

  @override
  Null get localVideo => null;

  @override
  Null get remoteVideo => null;

  @override
  final CaptionLog captions = CaptionLog(me: 'me', language: 'en')
    ..add(
      const Caption(
        id: '1',
        speaker: 'w',
        sourceLanguage: 'ja',
        language: 'en',
        source: '配電盤の遮断器を切ってから、冷却水ポンプの止め弁を閉めてください。',
        translation: 'Turn off the circuit breaker, then close the stop valve.',
        translationFinal: true,
        terms: [Term('配電盤', 'distribution board')],
      ),
    );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Peer extends Fake implements RemoteParticipant {
  @override
  String get identity => 'w';

  @override
  String get name => '長い名前の支援者 Alexandra Thompson';

  @override
  bool get isMuted => true;

  @override
  bool get isSpeaking => false;

  @override
  UnmodifiableMapView<String, String> get attributes =>
      UnmodifiableMapView(const {'language': 'pt-BR'});
}

class _Camera extends Fake implements VideoInput {
  @override
  bool get canSwitch => true;

  @override
  Future<LocalVideoTrack> open() => throw UnimplementedError();
}

class _Fake extends Fake implements AudioInput, AudioOutput, Alerts {}

class _Link extends Fake implements ServerLink {
  _Link(this.offline);

  @override
  final bool offline;
}
