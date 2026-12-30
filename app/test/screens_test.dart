import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:remote_assist/call/audio_policy.dart';
import 'package:remote_assist/call/call_controller.dart' show EndReason;
import 'package:remote_assist/call/caption.dart';
import 'package:remote_assist/call/still.dart';
import 'package:remote_assist/core/api_client.dart';
import 'package:remote_assist/core/languages.dart';
import 'package:remote_assist/core/session.dart';
import 'package:remote_assist/core/server_link.dart';
import 'package:remote_assist/core/settings.dart';
import 'package:remote_assist/devices/devices.dart'
    show Alerts, PhotoInput, VoiceInput, VoiceOutput, voiceRate;
import 'package:remote_assist/l10n/delegates.dart';
import 'package:remote_assist/l10n/strings.dart';
import 'package:remote_assist/main.dart';
import 'package:remote_assist/screens/answer_card.dart';
import 'package:remote_assist/screens/ask_alone_screen.dart';
import 'package:remote_assist/screens/ask_sheet.dart';
import 'package:remote_assist/screens/ask_voice.dart';
import 'package:remote_assist/screens/broadcast_list_screen.dart';
import 'package:remote_assist/screens/call_context.dart';
import 'package:remote_assist/screens/call_screen.dart';
import 'package:remote_assist/screens/caption_panel.dart';
import 'package:remote_assist/screens/fit_text.dart';
import 'package:remote_assist/screens/history_detail_screen.dart';
import 'package:remote_assist/screens/history_screen.dart';
import 'package:remote_assist/screens/home_screen.dart';
import 'package:remote_assist/screens/join_organization_screen.dart';
import 'package:remote_assist/screens/language_picker.dart';
import 'package:remote_assist/screens/link_frame.dart';
import 'package:remote_assist/screens/retention.dart';
import 'package:remote_assist/screens/settings_screen.dart';
import 'package:remote_assist/screens/sign_in_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

const signedInUser = {'user_id': 'me', 'name': '山田', 'organization': '山田工業'};

/// サーバーの代わり。受け取った変更は [requests] に残る。
class FakeServer {
  FakeServer({
    this.entra = false,
    this.recording = true,
    this.scenes = false,
    this.assist = false,
    this.voice = false,
    this.organization = '山田工業',
    this.serverLanguages = const ['ja', 'en', 'zh', 'vi', 'th', 'pt-BR'],
    this.report = savedReport,
  });

  static const savedReport = {
    'state': 'saved',
    'summary': {'ja': '冷却水ポンプの漏れを調べた。', 'en': 'They looked into a leak in the cooling water pump.'},
    'summary_unproven': false,
    'items': [
      {
        'kind': 'remaining',
        'texts': {'ja': 'オイルシールを交換する', 'en': 'Replace the oil seal'},
        'captions': ['2'],
        'unproven': false,
      },
      {
        'kind': 'finding',
        'texts': {'ja': '圧力は0.53だった', 'en': 'The pressure was 0.53'},
        'captions': ['1'],
        'unproven': true,
      },
    ],
  };

  final bool entra;
  final bool scenes;
  bool assist;
  final bool voice;
  final List<String>? serverLanguages;

  /// nullなら、まとめを返さない古いサーバー。
  final Map<String, Object>? report;
  bool recording;
  String? organization;
  int recordingDays = 30;
  bool deleted = false;
  List<Map<String, dynamic>> broadcasts = [];
  List<Map<String, dynamic>> recordings = [
    {'state': 'processing', 'started_at': '2026-12-01T01:00:00Z', 'seconds': null, 'url': null},
    {'state': 'failed', 'started_at': '2026-12-01T01:10:00Z', 'seconds': null, 'url': null},
  ];
  final requests = <String>[];
  String answer = '{"text":"型番は"}\n{"text":"A-1です。"}\n{"done":true}\n';
  Map<String, String> heard = {'text': '型番は？'};
  String spoken = '';
  String? spokenError;

  /// 終わるまで、写真を添えた質問に答えない。
  Completer<void>? thinking;

  /// 圏外にする。
  void cut() => broken = () async => throw http.ClientException('offline');

  /// 決めると、そのとおりに返す。nullなら、いつもどおりに返す。
  Future<http.Response> Function()? broken;

  late final client = MockClient((request) async {
    if (broken case final reply?) return reply();
    final body = request.body.isEmpty ? null : jsonDecode(request.body);
    if (request.method != 'GET') {
      requests.add('${request.method} ${request.url.path} ${request.body}');
    }
    Object? reply;
    var status = 200;
    switch ((request.method, request.url.path)) {
      case (_, '/v1/info'):
        reply = {
          'login': {
            'type': entra ? 'entra' : 'access_code',
            'discovery_url': 'https://login.test',
            'client_id': 'app',
            'scopes': ['openid'],
          },
          'recording_available': recording,
          'languages': ?serverLanguages,
          if (scenes)
            'scenes': [
              {
                'id': 'construction',
                'names': {'ja': '工事現場', 'en': 'Construction site', 'zh': '施工现场'},
              },
              {
                'id': 'service',
                'names': {'ja': '接客', 'en': 'Customer service', 'zh': '服务业'},
              },
            ],
        };
      case (_, '/v1/me'):
        expectSync(request.headers['authorization'], startsWith('Bearer '));
        reply = {
          'user_id': 'me',
          'name': '山田',
          'organization': organization,
          'assist': assist,
          'voice': voice,
        };
      case (_, '/v1/organization'):
        if (body['invite'] == 'GOOD') {
          organization = '山田工業';
          status = 204;
        } else {
          status = 403;
          reply = {'detail': 'invalid_invite'};
        }
      case ('POST', '/v1/questions/voice'):
        reply = heard;
        if (heard.containsKey('detail')) status = 503;
      case ('POST', '/v1/questions/spoken'):
        if (spokenError case final error?) {
          return http.Response('{"detail":"$error"}', error == 'assist_limit' ? 429 : 503);
        }
        return http.Response.bytes(utf8.encode(spoken), 200);
      case ('POST', '/v1/questions'):
        await thinking?.future;
        return http.Response.bytes(utf8.encode(answer), 200);
      case ('GET', '/v1/broadcasts'):
        reply = broadcasts;
      case ('GET', '/v1/history'):
        reply = [if (!deleted) history];
      case ('GET', _):
        reply = {
          ...history,
          'report': ?report,
          'recordings': recordings,
          'captions': [
            for (final (id, speaker, from, to) in [
              ('1', 'me', 'ja', 'en'),
              ('2', 'w', 'en', 'ja'),
              ('3', 'w', 'en', 'zh'),
            ])
              {
                'id': id,
                'speaker': speaker,
                'source_language': from,
                'language': to,
                'source': '原文$id 配電盤の遮断器を切ってから、冷却水ポンプの止め弁を閉めてください。',
                'translation': '訳$id Turn off the circuit breaker in the distribution board.',
                'terms': [
                  {'source': '配電盤', 'target': 'distribution board'},
                ],
              },
          ],
        };
      case ('PATCH', _):
        recordingDays = body['recording_days'] as int;
        status = 204;
      case ('DELETE', _):
        deleted = true;
        status = 204;
      default:
        status = 404;
    }
    return http.Response.bytes(status == 204 ? [] : utf8.encode(jsonEncode(reply)), status);
  });

  Map<String, dynamic> get history => {
    'id': 'b_1',
    'started_at': '2026-12-01T01:00:00Z',
    'ended_at': '2026-12-01T01:25:00Z',
    'mine': true,
    'people': [
      {'id': 'me', 'name': '山田', 'language': 'ja', 'role': 'broadcaster'},
      {'id': 'w', 'name': 'Alexandra Thompson', 'language': 'en', 'role': 'supporter'},
    ],
    'has_recording': true,
    'recording_days': recordingDays,
    'has_captions': true,
    'captions_days': null,
  };
}

/// Microsoftの画面の代わり。
class FakeEntra extends EntraAuth {
  FakeEntra(this.result);

  final Tokens? result;
  int renewals = 0;

  @override
  Future<Tokens?> signIn(EntraLogin login) async => result;

  @override
  Future<Tokens> renew(Tokens old) async {
    renewals++;
    await Future<void>.delayed(const Duration(milliseconds: 1));
    return Tokens(
      access: 'renewed',
      refresh: old.refresh,
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      login: old.login,
    );
  }
}

/// 書き込めない保管場所。
class _FullVault extends TokenVault {
  const _FullVault(super.prefs);

  @override
  Future<void> write(Tokens? tokens) async => throw PlatformException(code: 'full');
}

/// 撮る前の映像を見せられない機器。スマートグラスのように、写真だけを撮る。
class FakePhoto implements PhotoInput {
  FakePhoto(this.photo);

  final ui.Image photo;
  final done = <String>[];
  bool denied = false;
  bool fails = false;
  Completer<void>? opening;

  /// 決めると、カメラを切り替えられる。終わるまで、切り替えが続く。
  Completer<void>? switching;

  /// 開いたままのカメラの数。
  int get held => done.where((d) => d == 'open').length - done.where((d) => d == 'close').length;

  @override
  bool get canSwitch => switching != null;

  @override
  Future<Null> open() async {
    await opening?.future;
    if (denied) throw StateError('denied');
    done.add('open');
  }

  @override
  Future<Null> switchCamera() async {
    await switching!.future;
  }

  @override
  Future<ui.Image> take() async {
    if (fails) throw StateError('no photo');
    done.add('take');
    return photo.clone();
  }

  @override
  Future<void> close() async => done.add('close');
}

/// マイクとスピーカーの代わり。鳴らしたものは [played] に残り、[end] で鳴り終わる。
class FakeVoice {
  bool denied = false;
  void Function(Uint8List pcm)? _onSound;
  bool get recording => _onSound != null;

  /// 1秒話して、黙る。マイクが閉じていれば、何も起きない。
  void say() {
    for (final (seconds, loud) in const [(1, true), (2, false)]) {
      _onSound?.call(
        Uint8List.sublistView(
          Int16List(voiceRate * seconds)..fillRange(0, voiceRate * seconds, loud ? 9000 : 0),
        ),
      );
    }
  }

  Completer<void>? opening;
  final played = <String>[];
  Completer<void>? _playing;
  late final VoiceInput input = _FakeInput(this);
  late final VoiceOutput output = _FakeOutput(this);

  bool get playing => _playing != null;

  void end() {
    _playing?.complete();
    _playing = null;
  }
}

class _FakeInput implements VoiceInput {
  _FakeInput(this.voice);

  final FakeVoice voice;

  @override
  Future<void> open(void Function(Uint8List pcm) onSound) async {
    await voice.opening?.future;
    if (voice.denied) throw StateError('denied');
    voice._onSound = onSound;
    onSound(Uint8List.fromList([1, 2]));
  }

  @override
  Future<void> close() async => voice._onSound = null;
}

class _FakeOutput implements VoiceOutput {
  _FakeOutput(this.voice);

  final FakeVoice voice;

  @override
  Future<void> play(Uint8List sound) {
    voice.played.add(utf8.decode(sound, allowMalformed: true));
    return (voice._playing = Completer<void>()).future;
  }

  @override
  Future<void> stop() async => voice.end();
}

/// 鳴らした合図。
class FakeAlerts implements Alerts {
  final rung = <String>[];

  @override
  void lost() => rung.add('切れた');

  @override
  void back() => rung.add('戻った');
}

const login = EntraLogin(discoveryUrl: 'https://login.test', clientId: 'app', scopes: ['openid']);

Future<Settings> settings({
  Tokens? tokens = const Tokens(access: 't'),
  String language = 'ja',
  FakeServer? server,
  EntraAuth auth = const EntraAuth(),
}) async {
  SharedPreferences.setMockInitialValues({
    'language': language,
    if (tokens != null) ...signedInUser,
  });
  SharedPreferences.resetStatic();
  FlutterSecureStorage.setMockInitialValues({
    if (tokens != null) 'session': jsonEncode(tokens.toJson()),
  });
  return Settings.load(client: (server ?? FakeServer()).client, auth: auth);
}

Widget app(Widget home, {String language = 'ja', double textScale = 1, ServerLink? link}) =>
    MaterialApp(
      locale: screenLocale(language),
      localizationsDelegates: localizationsDelegates,
      supportedLocales: Strings.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: link == null ? child! : LinkFrame(link: link, child: child!),
      ),
      home: home,
    );

/// 本物のアプリと同じく、画面の上に、通信の知らせを出す。
Widget framed(Settings settings, Widget home) => app(home, link: settings.link);

/// 左半分が赤、右半分が青の映像。
Future<ui.Image> halves() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawRect(const Rect.fromLTWH(0, 0, 800, 900), Paint()..color = const Color(0xFFFF0000))
    ..drawRect(const Rect.fromLTWH(800, 0, 800, 900), Paint()..color = const Color(0xFF0000FF));
  return recorder.endRecording().toImage(1600, 900);
}

/// 画像の変換は、テストの時計では進まない。
AskAloneScreen askAlone(Settings settings, PhotoInput camera, [FakeVoice? voice, Alerts? alerts]) {
  voice ??= FakeVoice();
  return AskAloneScreen(
    key: UniqueKey(),
    settings: settings,
    camera: camera,
    voiceInput: voice.input,
    voiceOutput: voice.output,
    alerts: alerts ?? FakeAlerts(),
    loadVoiceModel: () async =>
        (samples) => samples.last > .1 ? 1.0 : 0.0,
  );
}

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pump();
}

void main() {
  testWidgets('ログインしていれば、配信と視聴を選べる', (tester) async {
    await tester.pumpWidget(RemoteAssistApp(settings: await settings()));
    await tester.pumpAndSettle();
    expect(find.text('配信する'), findsOneWidget);
    expect(find.text('配信を見る'), findsOneWidget);
    await tester.tap(find.text('日本語'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('中文（简体）'));
    await tester.pumpAndSettle();
    expect(find.text('观看直播'), findsOneWidget);
  });

  testWidgets('圏外の間はホームのボタンを淡くし、押すと確かめてから開く', (tester) async {
    final server = FakeServer(), s = await settings(server: server);
    await tester.pumpWidget(framed(s, HomeScreen(settings: s)));
    await tester.pumpAndSettle();
    Color? watch() => tester
        .widget<Material>(
          find.ancestor(of: find.text('配信を見る'), matching: find.byType(Material)).first,
        )
        .color;
    final usual = watch();
    server.cut();
    await s.link.check();
    await tester.pump();
    expect(find.text('オフラインです'), findsOneWidget);
    expect(watch(), isNot(usual));
    await tester.tap(find.text('配信を見る'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(BroadcastListScreen), findsNothing);
    server.broken = null; // 帯が消える前に押しても、待たずに開ける
    await tester.tap(find.text('配信を見る'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(BroadcastListScreen), findsOneWidget);
    expect(find.text('つながりました'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    s.link.dispose();
  });

  const live = {
    'id': 'b_1',
    'broadcaster_name': '田中 太郎',
    'language': 'en',
    'started_at': '2026-12-01T01:00:00Z',
    'available': true,
    'keep_recording': false,
    'keep_captions': false,
  };
  final failures = <(String, Future<http.Response> Function(), String)>[
    ('サーバーの不具合', () async => http.Response('Internal Server Error', 500), 'うまくいきませんでした'),
    ('混雑', () async => http.Response('{"detail":"server_unavailable"}', 503), 'うまくいきませんでした'),
    ('圏外', () async => throw http.ClientException('offline'), 'オフラインです'),
    ('形の違う返事', () async => http.Response('{"items":[{}]}', 200), 'うまくいきませんでした'),
    ('無線LANのログイン画面', () async => http.Response('<html></html>', 200), 'サーバーのURLを確認'),
    ('サインインの期限切れ', () async => http.Response('{"detail":"sign_in_required"}', 401), 'もう一度サインイン'),
  ];
  for (final (name, reply, message) in failures) {
    testWidgets('配信の一覧: $nameのときは知らせ、直ると自分で元に戻る', (tester) async {
      final server = FakeServer()
        ..broadcasts = [live]
        ..broken = reply;
      final s = await settings(server: server);
      await tester.pumpWidget(framed(s, BroadcastListScreen(settings: s)));
      await tester.pump();
      expect(find.textContaining(message), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      server.broken = null;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.textContaining(message), findsNothing);
      expect(find.text('田中 太郎'), findsOneWidget);
      server.broken = reply; // 出ていた一覧は残したまま、知らせる
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.textContaining(message), findsOneWidget);
      expect(find.text('田中 太郎'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      s.link.dispose();
    });

    testWidgets('履歴: $nameのときは知らせ、引っ張ると読み直せる', (tester) async {
      final server = FakeServer()..broken = reply;
      final s = await settings(server: server);
      await tester.pumpWidget(framed(s, HistoryScreen(settings: s)));
      await tester.pump();
      expect(find.textContaining(message), findsOneWidget);
      server.broken = null;
      if (name == '圏外') {
        await tester.pump(const Duration(seconds: 3)); // 何もしなくても、つながると読み直す
        await tester.pumpAndSettle();
        expect(find.textContaining('Alexandra Thompson'), findsOneWidget);
        s.link.dispose();
        return;
      }
      await tester.fling(find.textContaining(message), const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      expect(find.textContaining('Alexandra Thompson'), findsOneWidget);
      server.broken = reply;
      await tester.tap(find.textContaining('Alexandra Thompson'));
      await tester.pumpAndSettle();
      expect(find.textContaining(message), findsOneWidget);
    });
  }

  testWidgets('サインインの期限が切れたら、その場でやり直せる', (tester) async {
    Future<http.Response> expired() async => http.Response('{"detail":"sign_in_required"}', 401);
    final button = find.widgetWithText(FilledButton, 'サインイン');
    for (final (icon, screen) in [
      (null, HomeScreen),
      (Icons.live_tv_rounded, BroadcastListScreen),
      (Icons.history, HistoryScreen),
    ]) {
      final server = FakeServer();
      final s = await settings(server: server);
      await tester.pumpWidget(RemoteAssistApp(key: UniqueKey(), settings: s));
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      server.broken = expired;
      if (icon == null) {
        await expectLater(s.api.me(), throwsA(isA<ApiException>()));
      } else {
        await tester.tap(find.byIcon(icon));
      }
      await tester.pumpAndSettle();
      expect(find.byType(screen), findsOneWidget);
      expect(button, findsOneWidget);
      expect(s.signedIn, isTrue, reason: '勝手にサインアウトすると、通話が途中で切れる');
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(SignInScreen), findsOneWidget);
      expect((s.signedIn, s.mustSignIn), (false, false));
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('2つのボタンを同時に押しても、1つだけ開く', (tester) async {
    await tester.pumpWidget(app(HomeScreen(settings: await settings())));
    await tester.pumpAndSettle();
    final first = await tester.startGesture(tester.getCenter(find.byIcon(Icons.history)));
    final second = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.settings_outlined)),
      pointer: 9,
    );
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    expect(find.byType(HistoryScreen), findsOneWidget);
    expect(find.byType(SettingsScreen, skipOffstage: false), findsNothing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
    await tester.tap(find.byIcon(Icons.settings_outlined)); // 戻った後は、また開ける
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  testWidgets('話す言語を、名前で探して選べる', (tester) async {
    final s = await settings();
    await s.refreshServerInfo();
    await tester.pumpWidget(RemoteAssistApp(settings: s));
    await tester.pumpAndSettle();
    await tester.tap(find.text('日本語'));
    await tester.pumpAndSettle();
    expect(find.text('最近使った言語'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'ない言語');
    await tester.pumpAndSettle();
    expect(find.text('見つかりません。別の呼び方で探してください'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'べとなむ');
    await tester.pumpAndSettle();
    expect(find.text('ベトナム語'), findsOneWidget);
    expect(find.byType(ListTile), findsOneWidget);
    await tester.tap(find.text('Tiếng Việt'));
    await tester.pumpAndSettle();
    expect(s.language, 'vi');
    expect(s.recentLanguages, ['vi', 'ja']);
    expect(find.text('Tiếng Việt'), findsOneWidget);
  });

  testWidgets('古いサーバーでは、そのサーバーが訳せる言語だけを選べる', (tester) async {
    final s = await settings(
      tokens: null,
      language: 'th',
      server: FakeServer(serverLanguages: null),
    );
    expect((s.language, s.selectableLanguages.length), ('th', 78)); // 確かめるまでは、選んだまま
    await s.refreshServerInfo();
    expect(s.language, 'en');
    expect(s.selectableLanguages.toSet(), {'ja', 'en', 'zh'});
  });

  testWidgets('右から左に書く言語の字幕は、右にそろえる', (tester) async {
    const caption = Caption(
      id: '1',
      speaker: 'w',
      sourceLanguage: 'ja',
      language: 'ar',
      source: 'バルブを開けてください。',
      translation: 'من فضلك افتح الصمام.',
      translationFinal: true,
    );
    await tester.pumpWidget(app(const Scaffold(body: CaptionTile(caption: caption, mine: false))));
    final translation = tester.widget<Text>(find.text(caption.translation));
    expect(
      (translation.textDirection, translation.textAlign),
      (TextDirection.rtl, TextAlign.right),
    );
    final source = tester.widget<Text>(find.text(caption.source));
    expect((source.textDirection, source.textAlign), (TextDirection.ltr, TextAlign.left));
  });

  testWidgets('翻訳が混み合っている間は、同じ言語の配信にだけ入れる', (tester) async {
    Map<String, dynamic> broadcast(String name, String language, {bool? canTranslate}) => {
      'id': name,
      'broadcaster_name': name,
      'language': language,
      'started_at': '2026-12-01T01:00:00Z',
      'available': true,
      'can_translate': ?canTranslate,
      'keep_recording': false,
      'keep_captions': false,
    };
    final server = FakeServer()
      ..broadcasts = [
        broadcast('Alex', 'en', canTranslate: false),
        broadcast('山田', 'ja', canTranslate: false),
        broadcast('古いサーバー', 'en'),
      ];
    await tester.pumpWidget(app(BroadcastListScreen(settings: await settings(server: server))));
    await tester.pumpAndSettle();
    bool enabled(String name) =>
        tester.widget<ListTile>(find.widgetWithText(ListTile, name)).enabled;
    expect((enabled('Alex'), enabled('山田'), enabled('古いサーバー')), (false, true, true));
    expect(find.text('混み合っています'), findsOneWidget);
    expect(find.text('入室できます'), findsNWidgets(2));
  });

  testWidgets('開発用のログインには名前とアクセスコードが必要', (tester) async {
    await tester.pumpWidget(RemoteAssistApp(settings: await settings(tokens: null)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'サインイン'));
    await tester.tap(find.widgetWithText(FilledButton, 'サインイン'));
    await tester.pump();
    expect(find.text('入力してください'), findsNWidgets(2));
  });

  testWidgets('接続先を切り替えると、場所ごとのURLを覚えている', (tester) async {
    tester.view
      ..physicalSize = const Size(600, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = await settings();
    await tester.pumpWidget(RemoteAssistApp(settings: s));
    await tester.pumpAndSettle();
    Future<void> openChooser() async {
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.text('変える'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'サインアウト'));
      await tester.pumpAndSettle();
      expect(s.signedIn, isFalse);
    }

    await openChooser();
    final url = find.widgetWithText(TextFormField, 'サーバーのURL');
    expect(tester.widget<TextFormField>(url).controller!.text, 'http://127.0.0.1:8000');

    // クラウドには、暗号化しない接続を使わせない
    await tester.tap(find.text('クラウド'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(url).controller!.text, isEmpty);
    await tester.enterText(url, 'http://cloud.test');
    await tester.tap(find.text('接続する'));
    await tester.pumpAndSettle();
    expect(find.text('クラウドのURLは https:// で始めてください'), findsOneWidget);
    expect((s.server, s.apiUrl), (ServerPlace.local, 'http://127.0.0.1:8000'));

    await tester.enterText(url, 'https://cloud.test/');
    await tester.tap(find.text('接続する'));
    await tester.pumpAndSettle();
    expect((s.server, s.apiUrl), (ServerPlace.cloud, 'https://cloud.test'));
    expect(find.widgetWithText(FilledButton, 'サインイン'), findsOneWidget);

    // 戻すときは、選ぶだけでつながる
    await tester.tap(find.text('接続先を変える'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ローカル'));
    await tester.pumpAndSettle();
    expect((s.server, s.apiUrl), (ServerPlace.local, 'http://127.0.0.1:8000'));
    expect(s.urlOf(ServerPlace.cloud), 'https://cloud.test');
  });

  testWidgets('応答しないサーバーを待っている間も、別の接続先を選べる', (tester) async {
    final stuck = Completer<http.Response>(), server = FakeServer();
    SharedPreferences.setMockInitialValues({
      'language': 'ja',
      'server': 'local',
      'local_url': 'http://192.168.1.20:8000',
      'cloud_url': 'https://cloud.test',
    });
    SharedPreferences.resetStatic();
    FlutterSecureStorage.setMockInitialValues({});
    final s = await Settings.load(
      client: MockClient(
        (request) => request.url.host == 'cloud.test'
            ? http.Response.fromStream(
                http.StreamedResponse(
                  Stream.fromFuture(server.client.get(request.url).then((r) => r.bodyBytes)),
                  200,
                ),
              )
            : stuck.future,
      ),
    );
    await tester.pumpWidget(RemoteAssistApp(settings: s));
    await tester.pump();
    await tester.tap(find.text('クラウド'));
    await tester.pumpAndSettle();
    expect((s.server, s.apiUrl), (ServerPlace.cloud, 'https://cloud.test'));
    // 後から届いた古い応答で、接続先が戻らない
    stuck.complete(await server.client.get(Uri.parse('http://x/v1/info')));
    await tester.pumpAndSettle();
    expect(s.server, ServerPlace.cloud);
    expect(find.widgetWithText(FilledButton, 'サインイン'), findsOneWidget);
  });

  test('接続先を替えた後に、前のサーバーの返事が届いても、混ざらない', () async {
    final late = Completer<void>();
    final before = FakeServer(serverLanguages: const ['ja', 'en'], recording: false, assist: true);
    final after = FakeServer(serverLanguages: const ['ja', 'vi']);
    SharedPreferences.setMockInitialValues({
      'language': 'ja',
      'server': 'local',
      'local_url': 'http://before.test',
      ...signedInUser,
    });
    SharedPreferences.resetStatic();
    FlutterSecureStorage.setMockInitialValues({
      'session': jsonEncode(const Tokens(access: 't').toJson()),
    });
    final s = await Settings.load(
      client: MockClient((request) async {
        if (request.url.host == 'before.test') await late.future;
        final server = request.url.host == 'before.test' ? before : after;
        return http.Response.fromStream(await server.client.send(http.Request('GET', request.url)));
      }),
    );
    await s.changeServer();
    await s.connect(ServerPlace.cloud, 'https://after.test');
    late.complete();
    await pumpEventQueue();
    expect(s.selectableLanguages, ['ja', 'vi']);
    expect(s.recordingAvailable, isTrue);
  });

  test('以前の版で覚えた接続先を引き継ぐ', () async {
    for (final (url, place) in [
      ('https://api.test', ServerPlace.cloud),
      ('http://192.168.1.20:8000', ServerPlace.local),
    ]) {
      SharedPreferences.setMockInitialValues({'api_url': url});
      SharedPreferences.resetStatic();
      FlutterSecureStorage.setMockInitialValues({});
      final s = await Settings.load(client: FakeServer().client);
      expect((s.server, s.apiUrl), (place, url));
    }
  });

  testWidgets('Entraでサインインし、招待コードで会社に参加すると、ホームに進む', (tester) async {
    final server = FakeServer(entra: true, organization: null);
    await tester.pumpWidget(
      RemoteAssistApp(
        settings: await settings(
          tokens: null,
          server: server,
          auth: FakeEntra(const Tokens(access: 'a', refresh: 'r', login: login)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('アクセスコード'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'サインイン'));
    await tester.pumpAndSettle();
    expect(find.text('会社に参加'), findsOneWidget);
    Future<void> join(String code) async {
      await tester.enterText(find.widgetWithText(TextFormField, '招待コード'), code);
      await tester.tap(find.widgetWithText(FilledButton, '参加する'));
      await tester.pumpAndSettle();
    }

    await join('BAD');
    expect(find.text('招待コードが正しくありません'), findsOneWidget);
    await join('GOOD');
    expect(find.text('配信する'), findsOneWidget);
  });

  testWidgets('Entraの画面を途中で閉じたら、サインインの画面に残る', (tester) async {
    final s = await settings(tokens: null, server: FakeServer(entra: true), auth: FakeEntra(null));
    await tester.pumpWidget(RemoteAssistApp(settings: s));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'サインイン'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'サインイン'), findsOneWidget);
    expect(s.signedIn, isFalse);
  });

  test('期限の近いトークンは、同時に使われても1回だけ更新する', () async {
    final auth = FakeEntra(null);
    final expiring = Tokens(
      access: 'old',
      refresh: 'r',
      expiresAt: DateTime.now().add(const Duration(minutes: 1)),
      login: login,
    );
    final s = await settings(tokens: expiring, auth: auth);
    await Future.wait([s.api.me(), s.api.me(), s.api.history()]);
    await s.api.me();
    expect(auth.renewals, 1);
    // 次に開いたときも、新しいトークンから始まる
    final saved = await const FlutterSecureStorage().read(key: 'session');
    expect(jsonDecode(saved!)['access'], 'renewed');
  });

  test('サインアウトしたら、端末のトークンを消せなくても、次に開いたときに戻らない', () async {
    final s = await settings();
    expect(s.signedIn, isTrue);
    await s.signOut();
    FlutterSecureStorage.setMockInitialValues({
      'session': jsonEncode(const Tokens(access: 't').toJson()),
    });
    expect((await Settings.load(client: FakeServer().client)).signedIn, isFalse);
  });

  test('新しいトークンを端末に保存できなくても、使い続けられる', () async {
    final expiring = Tokens(
      access: 'old',
      refresh: 'r',
      expiresAt: DateTime.now().add(const Duration(minutes: 1)),
      login: login,
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final keeper = SessionKeeper(_FullVault(prefs), FakeEntra(null), expiring);
    expect(await keeper.token(), 'renewed');
    expect(await keeper.token(), 'renewed');
  });

  testWidgets('録画と字幕は、残すかと期間を別々に設定できる', (tester) async {
    tester.view
      ..physicalSize = const Size(600, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = await settings();
    await s.refreshServerInfo();
    await tester.pumpWidget(app(SettingsScreen(settings: s)));
    await tester.pumpAndSettle();
    expect((s.retention.recording, s.retention.captions), (false, false)); // 既定は残さない
    expect(find.text('録画の保存期間'), findsNothing);

    await tester.tap(find.text('録画を残す'));
    await tester.tap(find.text('字幕を残す'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('録画の保存期間'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1年'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('字幕の保存期間'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自動で消さない'));
    await tester.pumpAndSettle();
    final kept = s.retention;
    expect((kept.recording, kept.recordingDays), (true, 365));
    expect((kept.captions, kept.captionsDays), (true, null));
  });

  testWidgets('設定から、使っているOSSのライセンスを開ける', (tester) async {
    tester.view
      ..physicalSize = const Size(600, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(SettingsScreen(settings: await settings())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('使っているOSSのライセンス'));
    await tester.pumpAndSettle();
    expect(find.byType(LicensePage), findsOneWidget);
  });

  testWidgets('配信の前に、作業の場面と内容を選べる', (tester) async {
    final s = await settings(server: FakeServer(scenes: true));
    await s.refreshServerInfo();
    CallContext picked = const CallContext();
    await tester.pumpWidget(
      app(
        Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => CallContextTile(
              scenes: s.scenes,
              value: picked,
              onChanged: (value) => setState(() => picked = value),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('作業の内容'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工事現場'));
    await tester.enterText(find.byType(TextField), ' 3階の足場 ');
    await tester.tap(find.text('決定'));
    await tester.pumpAndSettle();
    expect((picked.scene, picked.topic), ('construction', '3階の足場'));
    expect(find.text('工事現場 / 3階の足場'), findsOneWidget);
  });

  test('選んだ場面を覚え、配信を始めるときにサーバーへ送る', () async {
    final server = FakeServer(scenes: true);
    final s = await settings(server: server);
    await s.refreshServerInfo();
    expect(s.scene, isNull);
    await s.setScene('construction');
    expect(s.scene, 'construction');
    await s.api
        .startBroadcast(
          'ja',
          about: CallContext(scene: s.scene, topic: '足場'),
        )
        .then<void>((_) {}, onError: (_) {});
    expect(server.requests.last, contains('"scene":"construction","topic":"足場"'));
    await s.setScene('gone'); // サーバーからなくなった場面
    expect(s.scene, isNull);
    final old = await settings(); // 場面を返さない、古いサーバー
    await old.refreshServerInfo();
    expect(old.scenes, isEmpty);
  });

  testWidgets('録画の保存先がないサーバーでは、録画を選べない', (tester) async {
    final s = await settings(server: FakeServer(recording: false));
    await s.setKeepRecording(true);
    expect(s.retention.recording, isFalse);
    await tester.pumpWidget(
      app(
        Scaffold(
          body: RetentionChips(
            retention: s.retention,
            recordingAvailable: s.recordingAvailable,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('録画'), findsNothing);
    expect(find.text('字幕'), findsOneWidget);
  });

  testWidgets('訳を待っているのか、訳せなかったのかが字幕で分かる', (tester) async {
    Future<void> show({required bool missed, required bool mine}) => tester.pumpWidget(
      app(
        Scaffold(
          body: CaptionTile(
            mine: mine,
            caption: Caption(
              id: '1',
              speaker: 'w',
              sourceLanguage: 'en',
              language: 'ja',
              source: 'Stop it',
              translation: '',
              translationFinal: false,
              missed: missed,
            ),
          ),
        ),
      ),
    );
    for (final mine in [true, false]) {
      await show(missed: false, mine: mine);
      await tester.pumpAndSettle();
      expect(find.text('訳しています…'), findsOneWidget);
      expect(find.text('Stop it'), findsOneWidget);
      await show(missed: true, mine: mine);
      await tester.pumpAndSettle();
      expect(find.text('訳せませんでした'), findsOneWidget);
    }
  });

  testWidgets('履歴で字幕を読み、期間を変え、削除できる', (tester) async {
    tester.view
      ..physicalSize = const Size(600, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final server = FakeServer();
    await tester.pumpWidget(app(HistoryScreen(settings: await settings(server: server))));
    await tester.pumpAndSettle();
    expect(find.textContaining('25分'), findsOneWidget);
    await tester.tap(find.text('Alexandra Thompson'));
    await tester.pumpAndSettle();
    expect(find.textContaining('原文1'), findsOneWidget);
    expect(find.textContaining('訳2'), findsOneWidget);
    expect(find.textContaining('訳3'), findsNothing); // 自分向けでない訳は出さない
    expect(find.text('録画を保存できませんでした'), findsOneWidget);

    // 過ぎている期間に縮めるとすぐ消えるので、確認する
    await tester.tap(find.text('録画の保存期間'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('7日'));
    await tester.pumpAndSettle();
    expect(find.text('すぐに削除されます'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(server.requests, isEmpty);
    await tester.tap(find.text('録画の保存期間'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('3年'));
    await tester.pumpAndSettle();
    expect(server.requests, ['PATCH /v1/history/b_1 {"recording_days":1095}']);
    expect(find.textContaining('3年'), findsOneWidget);

    await tester.tap(find.byTooltip('この履歴を削除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '削除'));
    await tester.pumpAndSettle();
    expect(find.text('残っている履歴はありません'), findsOneWidget);
  });

  testWidgets('サインアウトした直後に、閉じる途中の履歴を描き直しても、壊れない', (tester) async {
    for (final (screen, content) in <(Widget Function(Settings), Type)>[
      ((s) => HistoryScreen(settings: s), ListTile),
      ((s) => HistoryDetailScreen(settings: s, id: 'b_1'), CustomScrollView),
    ]) {
      final s = await settings();
      await tester.pumpWidget(app(screen(s)));
      await tester.pumpAndSettle();
      expect(find.byType(content), findsWidgets);
      await s.signOut();
      await tester.pumpWidget(app(screen(s), language: 'en')); // 開いている画面を、そのまま描き直す
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(content), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('録画の保存先を外したサーバーでも、履歴の字幕は読める', (tester) async {
    final server = FakeServer()
      ..recordings = [
        {'state': 'saved', 'started_at': '2026-12-01T01:00:00Z', 'seconds': 60, 'url': null},
      ];
    final s = await settings(server: server);
    await tester.pumpWidget(app(HistoryDetailScreen(settings: s, id: 'b_1')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('再生できませんでした'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('訳2'), 200);
  });

  testWidgets('通話のまとめを、自分の言語で、もとの字幕と一緒に読める', (tester) async {
    tester.view
      ..physicalSize = const Size(600, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
      call,
    ) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await tester.pumpWidget(app(HistoryDetailScreen(settings: await settings(), id: 'b_1')));
    await tester.pumpAndSettle();
    expect(find.text('冷却水ポンプの漏れを調べた。'), findsOneWidget);
    expect(find.text('Replace the oil seal'), findsNothing);
    expect(find.text('字幕にない数値があります。確かめてください'), findsOneWidget);
    expect(find.text('行った作業'), findsNothing); // 項目のない見出しは出さない
    // 届いた順ではなく、見出しの順に並べる
    expect(
      tester.getTopLeft(find.text('確認した状態')).dy,
      lessThan(tester.getTopLeft(find.text('残っている作業')).dy),
    );

    await tester.tap(find.byTooltip('まとめをコピー'));
    await tester.pumpAndSettle();
    expect(copied, contains('山田 / Alexandra Thompson'));
    expect(copied, contains('・圧力は0.53だった（字幕にない数値があります。確かめてください）'));
    expect(copied, contains('AIが字幕から作りました'));

    await tester.tap(find.text('オイルシールを交換する'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(BottomSheet), matching: find.textContaining('訳2')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(BottomSheet), matching: find.textContaining('原文1')),
      findsNothing,
    );
  });

  testWidgets('まとめがないときや、まだのときも、字幕は読める', (tester) async {
    tester.view
      ..physicalSize = const Size(600, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (report, shown) in [
      (null, null),
      (
        const {'state': 'working', 'summary': {}, 'summary_unproven': false, 'items': []},
        'まとめを作っています',
      ),
      (
        const {'state': 'failed', 'summary': {}, 'summary_unproven': false, 'items': []},
        '作れませんでした',
      ),
    ]) {
      final server = FakeServer(report: report);
      await tester.pumpWidget(
        app(
          HistoryDetailScreen(
            key: UniqueKey(),
            settings: await settings(server: server),
            id: 'b_1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('まとめ'), shown == null ? findsNothing : findsOneWidget);
      if (shown != null) expect(find.textContaining(shown), findsOneWidget);
      expect(find.textContaining('原文1'), findsOneWidget);
    }
  });

  test('映像の1枚を、枠の範囲だけ切り出してJPEGにする', () async {
    final still = await halves();
    final all = img.decodeJpg(await encodeStill(still, const Rect.fromLTWH(0, 0, 1, 1)))!;
    expect((all.width, all.height), (1280, 720)); // 大きすぎる画像は縮める
    final right = img.decodeJpg(await encodeStill(still, const Rect.fromLTRB(.5, .5, 1, 1)))!;
    expect((right.width, right.height), (800, 450));
    final pixel = right.getPixel(10, 10);
    expect((pixel.r < 40, pixel.b > 200), (true, true));
  });

  test('AIの答えを、届いた分から受け取る', () async {
    Stream<Object> ask(int status, String body) =>
        ApiClient(
              baseUrl: 'http://x',
              client: MockClient.streaming((request, sent) async {
                final question = jsonDecode(await sent.bytesToString()) as Map<String, dynamic>;
                expect(request.url.path, '/v1/broadcasts/b_1/questions');
                expect(question, {'image': '/9j/', 'question': '型番は？'});
                final bytes = utf8.encode(body);
                // 文字の途中で分かれて届いても、読めるようにする
                return http.StreamedResponse(
                  Stream.fromIterable([
                    for (final b in bytes) [b],
                  ]),
                  status,
                );
              }),
            )
            .ask('b_1', image: Uint8List.fromList([0xff, 0xd8, 0xff]), question: '型番は？')
            .map((part) => part.sound ?? part.text);
    Matcher error(String code) =>
        emitsError(isA<ApiException>().having((e) => e.code, 'code', code));

    expect(await ask(200, '{"text":"型番は"}\n{"text":"A-1"}\n{"done":true}\n').toList(), [
      '型番は',
      'A-1',
    ]);
    await expectLater(
      ask(200, '{"text":"型"}\n{"error":"assist_timeout"}\n'),
      emitsInOrder(['型', error('assist_timeout')]),
    );
    expect(await ask(200, '{"text":"型"}\n{"sound":"SUQz"}\n{"done":true}\n').toList(), [
      '型',
      utf8.encode('ID3'),
    ]);
    // 途中で切れた答えを、終わったものとして見せない
    await expectLater(ask(200, '{"text":"型"}\n'), emitsInOrder(['型', error('offline')]));
    await expectLater(ask(429, '{"detail":"assist_limit"}'), error('assist_limit'));
  });

  testWidgets('映像の1枚を拡大して、AIに聞ける', (tester) async {
    final still = (await tester.runAsync(halves))!;
    final sent = <(Uint8List, String)>[];
    var answers = StreamController<AnswerPart>();
    await tester.pumpWidget(
      app(
        Scaffold(
          body: AskSheet(
            link: ServerLink((_) async => true),
            language: 'ja',
            capture: () async => still.clone(),
            ask: (image, question) {
              sent.add((image, question));
              return answers.stream;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    // 右上を2倍に拡大する
    final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    final size = tester.getSize(find.byType(InteractiveViewer));
    viewer.transformationController!.value = Matrix4.identity()
      ..translateByDouble(-size.width, 0, 0, 1)
      ..scaleByDouble(2, 2, 1, 1);
    await tester.tap(find.text('型番と製造番号を読んでください'));
    await settle(tester);
    expect(sent.single.$2, '型番と製造番号を読んでください');
    final image = img.decodeJpg(sent.single.$1)!;
    expect((image.width, image.height), (800, 450));
    expect(image.getPixel(5, 5).b, greaterThan(200));
    expect(find.text('画像を見ています…'), findsOneWidget);
    answers
      ..add(const AnswerPart(text: '型番は'))
      ..add(const AnswerPart(text: 'A-1です。'));
    await tester.pump();
    await tester.pump();
    expect(find.text('型番はA-1です。'), findsOneWidget);
    expect(find.text('AIの参考回答'), findsOneWidget);
    await answers.close();
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('間違うことがあります'), findsOneWidget);

    answers = StreamController<AnswerPart>();
    await tester.enterText(find.byType(TextField), ' 製造年は？ ');
    await tester.ensureVisible(find.byTooltip('AIに送る'));
    await tester.pump();
    await tester.tap(find.byTooltip('AIに送る'));
    await settle(tester);
    expect(sent.last.$2, '製造年は？');
    expect(find.text('型番はA-1です。'), findsNothing); // 前の答えを、次の質問の答えと間違えさせない
    answers.addError(const ApiException('assist_limit'));
    await tester.pump();
    await tester.pump();
    expect(find.text('この通話で質問できる回数を使い切りました'), findsOneWidget);
    unawaited(answers.close());
  });

  testWidgets('右から左に書く言語の答えは、右から並べる', (tester) async {
    Future<void> show(String asked, String answer, String language) => tester.pumpWidget(
      app(
        Scaffold(
          body: AnswerCard(
            asked: asked,
            byVoice: false,
            picture: null,
            answer: answer,
            language: language,
            busy: false,
            error: null,
            reader: null,
          ),
        ),
      ),
    );
    await show('ما رقم الطراز؟', 'ABC-1 هو رقم الطراز.', 'ar');
    final shown = find.descendant(of: find.byType(SelectionArea), matching: find.byType(Text));
    TextDirection? answer() => tester.widget<Text>(shown).textDirection;
    TextDirection? asked(String text) =>
        tester.widget<RichText>(find.textContaining(text, findRichText: true).first).textDirection;
    expect(answer(), TextDirection.rtl);
    expect(asked('ما رقم الطراز؟'), TextDirection.rtl);
    // 画面の読み上げ機能には、入力欄ではなく、文字として伝える（ブラウザ版の入力欄は、押すまで中身が空）
    final read = tester.getSemantics(shown);
    expect(read.label, contains('ABC-1 هو رقم الطراز.'));
    expect(read.flagsCollection.isTextField, isFalse);
    // 用意した質問は、画面の言語で書いてある
    await show('What is the model number?', 'ABC-1 هو رقم الطراز.', 'ar');
    expect((asked('What is'), answer()), (TextDirection.ltr, TextDirection.rtl));
    await show('Số kiểu máy là gì?', 'ABC-1', 'vi');
    expect((asked('Số kiểu'), answer()), (TextDirection.ltr, TextDirection.ltr));
  });

  testWidgets('映像を取り込めなければ、撮り直せる', (tester) async {
    final still = (await tester.runAsync(halves))!;
    var tries = 0;
    await tester.pumpWidget(
      app(
        Scaffold(
          body: AskSheet(
            link: ServerLink((_) async => true),
            language: 'ja',
            capture: () async => tries++ == 0 ? throw StateError('no video') : still.clone(),
            ask: (_, _) => fail('送る画像がない'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('映像を取り込めませんでした'), findsOneWidget);
    await tester.tap(find.text('型番と製造番号を読んでください'));
    await tester.tap(find.byTooltip('撮り直す'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.textContaining('映像が粗く'), findsNothing);
  });

  testWidgets('粗い映像では、読み違えやすいことを知らせる', (tester) async {
    final still = (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xFF808080), BlendMode.src);
      return recorder.endRecording().toImage(640, 360);
    }))!;
    await tester.pumpWidget(
      app(
        Scaffold(
          body: AskSheet(
            link: ServerLink((_) async => true),
            language: 'ja',
            capture: () async => still.clone(),
            ask: (_, _) => const Stream.empty(),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('映像が粗く'), findsOneWidget);
  });

  testWidgets('通話をせずに、写真を撮ってAIに聞ける', (tester) async {
    final server = FakeServer(assist: true, scenes: true);
    final s = await settings(server: server);
    await s.refreshServerInfo();
    final camera = FakePhoto((await tester.runAsync(halves))!);
    await tester.pumpWidget(app(askAlone(s, camera)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('作業の場面を選ぶ'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工事現場'));
    await tester.pumpAndSettle();
    expect((s.scene, find.text('工事現場').evaluate().length), ('construction', 1));

    // 撮れなければ知らせ、もう一度押せる
    camera.fails = true;
    final shutter = tester.getSemantics(find.byIcon(Icons.photo_camera));
    expect((shutter.label, shutter.tooltip), ('', '撮影する')); // 両方にあると、2回読み上げられる
    await tester.tap(find.byTooltip('撮影する'));
    await tester.pumpAndSettle();
    expect(find.textContaining('撮影できませんでした'), findsOneWidget);
    camera.fails = false;
    await tester.longPress(find.byTooltip('撮影する')); // 手袋をしていると、長く押すことがある
    await tester.pumpAndSettle();
    expect(camera.done, ['open', 'take', 'close']);
    expect(find.textContaining('相手にも'), findsNothing);
    expect(find.textContaining('端末にもサーバーにも残しません'), findsOneWidget);

    await tester.tap(find.text('これが何かを教えてください'));
    await settle(tester);
    await settle(tester); // 通信の終わりも、テストの時計では進まない
    await tester.pumpAndSettle();
    final sent = server.requests.single;
    expect(sent, startsWith('POST /v1/questions {"image":"/9j/'));
    expect(
      sent,
      endsWith(
        '"question":"これが何かを教えてください","language":"ja","scene":"construction","aloud":false,"before":[]}',
      ),
    );
    expect(find.text('型番はA-1です。'), findsOneWidget);
    expect(find.textContaining('間違うことがあります'), findsOneWidget);

    // 撮り直すのをやめると、前の答えに戻る
    await tester.tap(find.byTooltip('撮り直す'));
    await tester.pumpAndSettle();
    expect(find.text('型番はA-1です。'), findsNothing);
    expect(camera.held, 1);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('型番はA-1です。'), findsOneWidget);
    expect(camera.held, 0);

    server.answer = '{"error":"assist_failed"}\n';
    await tester.tap(find.byTooltip('撮り直す'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('撮影する'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('計器の値を読んでください'));
    await settle(tester);
    await settle(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('答えを受け取れませんでした'), findsOneWidget);
    expect(camera.held, 0);
  });

  testWidgets('圏外の間は質問を預かり、つながると送る。やめることもできる', (tester) async {
    final server = FakeServer(assist: true), s = await settings(server: server);
    await s.refreshServerInfo();
    final camera = FakePhoto((await tester.runAsync(halves))!);
    await tester.pumpWidget(framed(s, askAlone(s, camera)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('撮影する'));
    await tester.pumpAndSettle();
    server.cut();
    await tester.tap(find.text('これが何かを教えてください'));
    await settle(tester);
    await tester.pump();
    expect(find.text('オフラインです'), findsOneWidget);
    expect(find.text('質問は預かり、つながると自動で送ります。'), findsOneWidget);
    expect(find.text('つながるのを待っています'), findsOneWidget);
    expect(find.text('画像を見ています…'), findsNothing);

    await tester.tap(find.text('送るのをやめる'));
    await tester.pump();
    expect(find.text('つながるのを待っています'), findsNothing);
    await tester.tap(find.text('計器の値を読んでください'));
    await settle(tester);
    expect(find.text('つながるのを待っています'), findsOneWidget);
    expect(server.requests, isEmpty);
    server.broken = null;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.pump();
    expect(find.text('つながりました'), findsOneWidget);
    expect(find.text('型番はA-1です。'), findsOneWidget);
    expect(server.requests.single, contains('"計器の値を読んでください"')); // やめた方は送らない
    await tester.pumpWidget(const SizedBox());
    expect(s.link.use, LinkUse.none);
    s.link.dispose();
  });

  testWidgets('通話中に圏外になったら、質問の画面の上にも知らせる', (tester) async {
    final still = (await tester.runAsync(halves))!;
    var up = true;
    final link = ServerLink((_) async => up)..use = LinkUse.calling;
    await tester.pumpWidget(
      app(
        Scaffold(
          body: AskSheet(
            link: link,
            language: 'ja',
            capture: () async => still.clone(),
            ask: (_, _) => const Stream.empty(),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('オフラインです'), findsNothing);
    up = false;
    await link.check();
    await tester.pump();
    expect(find.text('オフラインです'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    link.dispose();
  });

  group('声で聞く', () {
    late FakeServer server;
    late FakeVoice voice;
    late Settings s;

    /// 写真を撮り、質問できるところまで進む。
    Future<void> open(WidgetTester tester) async {
      server = FakeServer(assist: true, voice: true);
      server.answer =
          '{"text":"型番はA-1です。"}\n{"sound":"${base64Encode([49])}"}\n'
          '{"text":"電圧は200Vです。"}\n{"sound":"${base64Encode([50])}"}\n{"done":true}\n';
      voice = FakeVoice();
      s = await settings(server: server);
      await s.refreshServerInfo();
      final photo = FakePhoto((await tester.runAsync(halves))!);
      await tester.pumpWidget(app(askAlone(s, photo, voice)));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('撮影する'));
      await tester.pumpAndSettle();
    }

    Future<void> press(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump();
    }

    /// 話し終えて、答えが届くまで待つ。
    Future<void> finish(WidgetTester tester) async {
      await press(tester, '話し終えたら押す');
      for (var i = 0; i < 4; i++) {
        await settle(tester);
      }
    }

    testWidgets('話した内容を見せて送り、答えを順に読み上げる', (tester) async {
      await open(tester);
      await press(tester, '声で聞く');
      expect(find.text('話してください（最長30秒）'), findsOneWidget);
      // 話している間は、撮り直しや、ほかの質問はできない
      final retake = find.widgetWithIcon(IconButton, Icons.photo_camera_outlined);
      expect(tester.widget<IconButton>(retake).onPressed, isNull);
      await finish(tester);
      expect(server.requests, [
        'POST /v1/questions/voice {"sound":"AQI=","language":"ja","scene":null}',
        allOf(startsWith('POST /v1/questions '), contains('"型番は？"'), contains('"aloud":true')),
      ]);
      expect(find.textContaining('型番は？'), findsOneWidget);
      expect(find.text('型番はA-1です。電圧は200Vです。'), findsOneWidget);
      expect(voice.played, ['1']); // 前の文が鳴り終わるまで、次を鳴らさない
      voice.end();
      await tester.pump();
      expect(voice.played, ['1', '2']);
      voice.end();
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byTooltip('答えをもう一度聞く'));
      await tester.pump();
      await tester.pump();
      expect(voice.played, ['1', '2', '1']);
      await tester.tap(find.byTooltip('読み上げを止める'));
      await tester.pump();
      await tester.pump();
      expect((voice.playing, voice.played.length), (false, 3));
      // 聞き違いを、文字でも直せる
      await tester.scrollUntilVisible(
        find.byType(TextField),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '型番は？');
    });

    testWidgets('聞き違えたら、読み上げを止めて言い直せる', (tester) async {
      await open(tester);
      await press(tester, '声で聞く');
      await finish(tester);
      expect(voice.playing, isTrue);
      expect(find.textContaining('聞き違えていたら'), findsOneWidget);
      server.heard = {'text': '電圧は？'};
      await press(tester, '声で聞く');
      expect((voice.playing, voice.recording), (false, true)); // 読み上げが、マイクに入らない
      await finish(tester);
      expect(server.requests.last, contains('"電圧は？"'));
      expect(voice.played, ['1', '1']);
    });

    testWidgets('答えの途中でも、やめて言い直せる', (tester) async {
      final still = (await tester.runAsync(halves))!;
      final answers = <StreamController<AnswerPart>>[];
      final voice = FakeVoice();
      final sheet = AskSheet(
        link: ServerLink((_) async => true),
        language: 'ja',
        capture: () async => still.clone(),
        ask: (_, _) => (answers..add(StreamController())).last.stream,
        alone: true,
        voice: AskVoice(
          input: voice.input,
          output: voice.output,
          hear: (_) async => '型番は？',
          settings: await settings(),
        ),
      );
      await tester.pumpWidget(app(Scaffold(body: sheet)));
      await tester.pumpAndSettle();
      await press(tester, '声で聞く');
      await finish(tester);
      answers.single
        ..add(const AnswerPart(text: '型番はA-1'))
        ..add(AnswerPart(sound: utf8.encode('1')));
      await tester.pump();
      await tester.pump();
      expect((voice.playing, find.text('型番はA-1').evaluate().length), (true, 1));
      await press(tester, '言い直す');
      expect((voice.playing, answers.single.hasListener), (false, false));
      expect(find.text('型番はA-1'), findsNothing); // 途中までの答えは、誤解のもとになる
      await finish(tester);
      expect(answers, hasLength(2));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('写真を用意している間に言い直すと、前の質問は送らない', (tester) async {
      await open(tester);
      await tester.tap(find.text('これが何かを教えてください'));
      await tester.pump();
      await press(tester, '声で聞く');
      await settle(tester);
      expect(voice.recording, isTrue);
      expect(server.requests, isEmpty);
    });

    testWidgets('読み上げを切ると鳴らさず、次からは声を作らない', (tester) async {
      await open(tester);
      await press(tester, '声で聞く');
      await finish(tester);
      await tester.tap(find.byTooltip('答えの読み上げを切る'));
      await tester.pumpAndSettle();
      expect(voice.playing, isFalse);
      await press(tester, '声で聞く');
      await finish(tester);
      expect(server.requests.last, contains('"aloud":false'));
      expect(voice.played, ['1']);
      expect(find.byTooltip('答えを読み上げる'), findsOneWidget);
    });

    testWidgets('聞き取れないときとマイクを使えないときは、知らせる', (tester) async {
      await open(tester);
      server.heard = {'text': ''};
      await press(tester, '声で聞く');
      await finish(tester);
      expect(find.textContaining('聞き取れませんでした'), findsOneWidget);
      server.heard = {'detail': 'voice_failed'};
      await press(tester, '声で聞く');
      await finish(tester);
      expect(find.textContaining('声を文字にできませんでした'), findsOneWidget);
      voice.denied = true;
      await press(tester, '声で聞く');
      expect(find.textContaining('マイクを使えません'), findsOneWidget);
      expect(server.requests.where((r) => r.startsWith('POST /v1/questions ')), isEmpty);
    });

    testWidgets('やめたときと、アプリを離れたときは、送らずにマイクを放す', (tester) async {
      await open(tester);
      await press(tester, '声で聞く');
      await tester.tap(find.byTooltip('話すのをやめる'));
      await tester.pumpAndSettle();
      expect((voice.recording, find.text('声で聞く').evaluate().length), (false, 1));

      await press(tester, '声で聞く');
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(voice.recording, isFalse);
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      // マイクを開くのを待つ間にやめても、後から録り始めない
      voice.opening = Completer();
      await press(tester, '声で聞く');
      expect(find.text('マイクを準備しています…'), findsOneWidget);
      await tester.tap(find.byTooltip('話すのをやめる'));
      voice.opening!.complete();
      await tester.pumpAndSettle();
      expect((voice.recording, find.text('声で聞く').evaluate().length), (false, 1));
      expect(server.requests, isEmpty);
    });

    testWidgets('アプリを離れると、読み上げを止める', (tester) async {
      await open(tester);
      await press(tester, '声で聞く');
      await finish(tester);
      expect(voice.playing, isTrue);
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(voice.playing, isFalse);
      expect(voice.played, ['1']); // 次の文も鳴らさない
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byTooltip('答えをもう一度聞く'), findsOneWidget);
    });

    testWidgets('圏外の間は声を預かり、つながると送る。やめることもできる', (tester) async {
      await open(tester);
      for (final drop in [true, false]) {
        await press(tester, '声で聞く');
        server.cut();
        await press(tester, '話し終えたら押す');
        await tester.pump();
        expect(voice.recording, isFalse);
        expect(find.text('つながるのを待っています'), findsOneWidget);
        if (drop) await tester.tap(find.byTooltip('送るのをやめる'));
        server.broken = null;
        await tester.pump(const Duration(seconds: 3));
        for (var i = 0; i < 4; i++) {
          await settle(tester);
        }
        expect(find.text('つながるのを待っています'), findsNothing);
        expect(server.requests, hasLength(drop ? 0 : 2));
      }
      expect(find.textContaining('型番は？'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      s.link.dispose();
    });

    testWidgets('30秒たつと、そこまでを送る', (tester) async {
      await open(tester);
      await press(tester, '声で聞く');
      await tester.pump(const Duration(seconds: 30));
      expect(voice.recording, isFalse);
      for (var i = 0; i < 4; i++) {
        await settle(tester);
      }
      expect(server.requests, hasLength(2));
    });

    testWidgets('声を使えないサーバーでは、ボタンを出さない', (tester) async {
      final s = await settings(server: FakeServer(assist: true));
      await s.refreshServerInfo();
      final photo = FakePhoto((await tester.runAsync(halves))!);
      await tester.pumpWidget(app(askAlone(s, photo)));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('撮影する'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.mic), findsNothing);
      expect(find.byTooltip('答えの読み上げを切る'), findsNothing);
    });
  });

  group('声だけで聞く', () {
    const photo = '{"photo":true}', done = '{"done":true}';
    const answered = '{"text":"「高温注意」です。"}\n{"sound":"MQ=="}\n'; // 音の中身は「1」
    late FakeServer server;
    late FakeVoice voice;
    late FakePhoto camera;
    late Settings s;
    late FakeAlerts alerts;

    Future<void> open(WidgetTester tester, {bool denied = false}) async {
      server = FakeServer(assist: true, voice: true)..answer = '$answered$done\n';
      voice = FakeVoice()..denied = denied;
      s = await settings(server: server);
      await s.refreshServerInfo();
      camera = FakePhoto((await tester.runAsync(halves))!);
      alerts = FakeAlerts();
      await tester.pumpWidget(app(askAlone(s, camera, voice, alerts)));
      await tester.pumpAndSettle();
    }

    /// [decision] は、聞き取った文の後に、サーバーが返すもの。
    Future<void> say(WidgetTester tester, String heard, String decision) async {
      server.spoken = '${jsonEncode({'heard': heard})}\n$decision\n$done\n';
      voice.say();
      for (var i = 0; i < 4; i++) {
        await settle(tester);
      }
    }

    Future<void> endReading(WidgetTester tester) async {
      while (voice.playing) {
        voice.end();
        await tester.pump();
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    testWidgets('開くとマイクが入り、話すだけで撮って答える', (tester) async {
      await open(tester);
      expect(find.text('そのまま話しかけてください'), findsOneWidget);
      expect(voice.recording, isTrue);
      server.thinking = Completer();
      await say(tester, 'この看板を翻訳して', photo);
      expect(voice.played, [startsWith('RIFF')]); // 撮ったことを、音で知らせる
      expect(find.text('画像を見ています…'), findsOneWidget);
      voice.end();
      server.thinking!.complete();
      await settle(tester);
      await tester.pump();
      expect(server.requests, [
        allOf(startsWith('POST /v1/questions/spoken '), contains('"before":[]')),
        allOf(startsWith('POST /v1/questions '), contains('"この看板を翻訳して"'), contains('"aloud":true')),
      ]);
      expect(camera.done, ['open', 'take']);
      expect(voice.recording, isFalse); // 読み上げが、マイクに入らない
      expect(find.text('「高温注意」です。'), findsOneWidget);
      await endReading(tester);
      expect(voice.played.last, '1');
      expect(voice.recording, isTrue); // 答えを残したまま、また聞いている
      expect(find.text('そのまま話しかけてください'), findsOneWidget);
      expect(find.text('「高温注意」です。'), findsOneWidget);

      // 写真が要らない質問には、撮った写真を送らない
      await say(tester, 'もう一度言って', answered);
      expect(server.requests, hasLength(3));
      expect(
        server.requests.last,
        contains('"before":[{"question":"この看板を翻訳して","answer":"「高温注意」です。"}]'),
      );
      expect(find.textContaining('もう一度言って'), findsOneWidget);
      expect(find.bySemanticsLabel('AIに送った画像'), findsNothing);
      await endReading(tester);
    });

    testWidgets('質問でない話には答えず、前の答えを残す', (tester) async {
      await open(tester);
      await say(tester, 'これは何？', photo);
      await endReading(tester);
      await say(tester, 'お昼どうする？', '{"ignored":true}');
      expect(server.requests, hasLength(3));
      expect(find.textContaining('「お昼どうする？」'), findsOneWidget);
      expect(find.text('「高温注意」です。'), findsOneWidget);
      expect((voice.recording, voice.playing), (true, false));
      await say(tester, '', '{"ignored":true}'); // 物音だけ
      expect(find.textContaining('質問ではない'), findsNothing);
    });

    testWidgets('答えを待つ間に話した質問にも、続けて答える', (tester) async {
      await open(tester);
      await s.setReadAloud(false);
      server.spoken = '{"heard":"これは？"}\n$answered$done\n';
      voice
        ..say()
        ..say();
      for (var i = 0; i < 4; i++) {
        await settle(tester);
      }
      expect(server.requests, hasLength(2));
      expect(voice.played, isEmpty);
      expect(voice.recording, isTrue);
    });

    /// 圏外のまま話し、預かったことを確かめる。
    Future<void> sayOffline(WidgetTester tester, {int times = 1}) async {
      server.cut();
      for (var i = 0; i < times; i++) {
        voice.say();
        await settle(tester);
      }
      await tester.pump();
      expect(find.text('つながるのを待っています'), findsOneWidget);
      expect(alerts.rung, ['切れた']);
      expect(server.requests, isEmpty);
      expect(voice.recording, isTrue);
    }

    Future<void> reconnect(WidgetTester tester) async {
      server.broken = null;
      await tester.pump(const Duration(seconds: 3));
      for (var i = 0; i < 12; i++) {
        await settle(tester);
      }
      expect(find.text('つながるのを待っています'), findsNothing);
    }

    testWidgets('圏外で話した質問は預かり、つながると、そのとき撮った写真と一緒に送る', (tester) async {
      await open(tester);
      server.spoken = '{"heard":"これは何？"}\n$photo\n$done\n';
      await sayOffline(tester);
      expect(camera.done, ['open', 'take']); // 話し終わったときに撮ってある
      await reconnect(tester);
      expect(server.requests, hasLength(2));
      expect(camera.done, ['open', 'take']);
      expect(find.text('「高温注意」です。'), findsOneWidget);
      await endReading(tester);
      expect(voice.recording, isTrue);
      await tester.pumpWidget(const SizedBox());
      s.link.dispose();
    });

    testWidgets('圏外の間に続けて話しても、順に答える。預かるのは、新しい方から決まった数まで', (tester) async {
      await open(tester);
      await s.setReadAloud(false);
      server.spoken = '{"heard":"これは？"}\n$answered$done\n';
      await sayOffline(tester, times: 6);
      await reconnect(tester);
      expect(server.requests, hasLength(4)); // 送りかけの1つと、預かった3つ
      expect(find.text('そのまま話しかけてください'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      s.link.dispose();
    });

    testWidgets('預かった質問を送るのをやめると、全部捨てて、また聞く', (tester) async {
      await open(tester);
      await sayOffline(tester, times: 3);
      await tester.tap(find.text('送るのをやめる'));
      await tester.pump();
      expect(find.text('そのまま話しかけてください'), findsOneWidget);
      expect(voice.recording, isTrue);
      await reconnect(tester);
      expect(server.requests, isEmpty);
      await say(tester, 'これは何？', photo); // 戻った後は、いつもどおりに答える
      expect(server.requests, hasLength(2));
      await endReading(tester);
      await tester.pumpWidget(const SizedBox());
      s.link.dispose();
    });

    testWidgets('答えの途中で圏外になったら、つながってから、もう一度初めから答える', (tester) async {
      await open(tester);
      server.thinking = Completer();
      await say(tester, 'これは何？', photo);
      voice.end();
      server.cut();
      server.thinking!.completeError(http.ClientException('closed'));
      server.thinking = null;
      await settle(tester);
      await tester.pump();
      expect(find.text('つながるのを待っています'), findsOneWidget);
      expect(voice.recording, isTrue); // 次の質問も聞ける
      await reconnect(tester);
      expect(find.text('「高温注意」です。'), findsOneWidget);
      expect(alerts.rung, ['切れた']);
      await endReading(tester);
      await tester.pumpWidget(const SizedBox());
      s.link.dispose();
    });

    testWidgets('失敗を知らせて、また聞く。回数を使い切ったら、マイクを切る', (tester) async {
      await open(tester);
      camera.fails = true;
      await say(tester, 'これは何？', photo);
      expect(find.text('撮影できませんでした。もう一度話してください。'), findsOneWidget);
      expect((server.requests.length, voice.recording), (1, true));
      server.spokenError = 'voice_failed';
      await say(tester, '', '');
      expect(find.textContaining('声を文字にできませんでした'), findsOneWidget);
      expect(voice.recording, isTrue);
      server.spokenError = 'assist_limit';
      await say(tester, '', '');
      expect(find.textContaining('使い切りました'), findsOneWidget);
      expect(voice.recording, isFalse);
    });

    testWidgets('マイクを切ると、次に開いたときも切れている', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('マイクを切る'));
      await tester.pumpAndSettle();
      expect(find.text('マイクは切れています'), findsOneWidget);
      expect(voice.recording, isFalse);
      await tester.pumpWidget(app(askAlone(s, camera, voice)));
      await tester.pumpAndSettle();
      expect(voice.recording, isFalse);
      expect(find.text('マイクは切れています'), findsOneWidget);
      await tester.tap(find.byTooltip('マイクを入れる'));
      await tester.pumpAndSettle();
      expect((voice.recording, s.handsFree), (true, true));
      await tester.tap(find.byTooltip('撮影する')); // 手で撮るときは、マイクを放す
      await tester.pumpAndSettle();
      expect(voice.recording, isFalse);
      expect(find.text('声で聞く'), findsOneWidget);
    });

    testWidgets('カメラを用意している間も、マイクを切れる', (tester) async {
      await open(tester);
      camera.opening = Completer();
      await tester.pumpWidget(app(askAlone(s, camera, voice)));
      await tester.pump();
      expect(find.text('マイクを準備しています…'), findsOneWidget);
      await tester.tap(find.byTooltip('マイクを切る'));
      await tester.pump();
      expect(find.text('マイクは切れています'), findsOneWidget);
      camera.opening!.complete();
      await tester.pumpAndSettle();
      expect((voice.recording, camera.held), (false, 1));
    });

    testWidgets('マイクを許可していなければ、手で使える', (tester) async {
      await open(tester, denied: true);
      expect(find.textContaining('マイクを使えません'), findsOneWidget);
      expect(find.byTooltip('撮影する'), findsOneWidget);
    });

    testWidgets('アプリを離れると、マイクを放して、戻るとまた聞く', (tester) async {
      await open(tester);
      await say(tester, 'これは何？', photo);
      expect(voice.playing, isTrue);
      void go(List<AppLifecycleState> states) =>
          states.forEach(tester.binding.handleAppLifecycleStateChanged);
      go(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
      await tester.pump();
      await tester.pump();
      expect((voice.playing, voice.recording, camera.held), (false, false, 0));
      go(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
      await tester.pumpAndSettle();
      expect((voice.recording, camera.held), (true, 1));
      expect(find.text('「高温注意」です。'), findsOneWidget); // 答えは残る
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect((voice.recording, camera.held), (false, 0));
    });
  });

  testWidgets('写真を撮る画面は、使わない間カメラを放す', (tester) async {
    final camera = FakePhoto((await tester.runAsync(halves))!);
    final screen = askAlone(await settings(), camera..denied = true);
    await tester.pumpWidget(app(screen));
    await tester.pumpAndSettle();
    expect(find.text('カメラを使えません'), findsOneWidget);
    camera.denied = false;
    await tester.tap(find.text('もう一度試す'));
    await tester.pumpAndSettle();
    expect(camera.held, 1);

    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    const leave = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
    go(leave);
    await tester.pump();
    expect(camera.held, 0);
    go(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await tester.pumpAndSettle();
    expect(camera.held, 1);

    // 開いている途中で閉じても、開いたままにしない
    go(leave);
    await tester.pump();
    camera.opening = Completer();
    go(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    camera.opening!.complete();
    await tester.pump();
    expect((camera.done.last, camera.held), ('close', 0));
  });

  testWidgets('カメラを切り替えている間にアプリを離れても、カメラを放し、戻るとまた使える', (tester) async {
    final camera = FakePhoto((await tester.runAsync(halves))!)..switching = Completer();
    final voice = FakeVoice();
    final s = await settings(server: FakeServer(assist: true, voice: true));
    await s.refreshServerInfo();
    await tester.pumpWidget(app(askAlone(s, camera, voice)));
    await tester.pumpAndSettle();
    expect((camera.held, voice.recording), (1, true));

    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    const leave = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
    const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];
    await tester.tap(find.byTooltip('カメラ切替'));
    await tester.pump();
    go(leave);
    await tester.pump();
    camera.switching!.complete();
    await tester.pump();
    await tester.pump();
    expect((camera.held, voice.recording), (0, false));
    go(back);
    await tester.pumpAndSettle();
    expect((camera.held, voice.recording), (1, true));

    // 切り替え終わる前に戻っても、また聞く
    camera.switching = Completer();
    await tester.tap(find.byTooltip('カメラ切替'));
    await tester.pump();
    go(leave);
    await tester.pump();
    go(back);
    await tester.pump();
    camera.switching!.complete();
    await tester.pumpAndSettle();
    expect((camera.held, voice.recording), (1, true));
  });

  testWidgets('マイクの用意を待つ間にアプリを離れても、戻るとまた使える', (tester) async {
    final camera = FakePhoto((await tester.runAsync(halves))!);
    final voice = FakeVoice()..opening = Completer();
    final s = await settings(server: FakeServer(assist: true, voice: true));
    await s.refreshServerInfo();
    await tester.pumpWidget(app(askAlone(s, camera, voice)));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect((camera.held, voice.recording), (1, false));
    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    go(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    await tester.pump();
    go(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await tester.pump();
    voice.opening!.complete();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect((camera.held, voice.recording), (1, true));
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('AIに聞けるかどうかは、サーバーと会社の設定で決まる', (tester) async {
    final server = FakeServer(assist: true);
    final s = await settings(server: server);
    await s.refreshServerInfo();
    await tester.pumpWidget(RemoteAssistApp(settings: s));
    await tester.pumpAndSettle();
    expect(find.text('AIに聞く'), findsOneWidget);
    server.assist = false;
    await s.refreshServerInfo();
    await tester.pumpAndSettle();
    expect(find.text('AIに聞く'), findsNothing);
    expect(find.text('配信する'), findsOneWidget);
  });

  testWidgets('終わった理由に合わせて、やり直しか履歴を選べる', (tester) async {
    final pressed = <String>[];
    Future<void> show(EndReason reason, {bool inHistory = false}) => tester.pumpWidget(
      app(
        Scaffold(
          body: CallEnded(
            reason: reason,
            inHistory: inHistory,
            onRetry: () => pressed.add('retry'),
            onHistory: () => pressed.add('history'),
            onBack: () => pressed.add('back'),
          ),
        ),
      ),
    );
    await show(EndReason.connectionLost);
    expect(find.textContaining('Wi-Fi'), findsOneWidget);
    await tester.tap(find.text('もう一度試す'));
    await tester.tap(find.text('戻る'));

    await show(EndReason.hungUp, inHistory: true);
    expect(find.text('もう一度試す'), findsNothing);
    await tester.tap(find.text('履歴を見る'));
    expect(pressed, ['retry', 'back', 'history']);

    // 残していない通話や、やり直しても変わらない理由では、戻るだけ
    for (final reason in [EndReason.hungUp, EndReason.busy, EndReason.openedElsewhere]) {
      await show(reason);
      expect(find.byWidgetPredicate((w) => w is ButtonStyleButton), findsOneWidget);
    }
  });

  testWidgets('長い言葉は、切ったり途中で折ったりせずに縮める', (tester) async {
    Future<Text> show(String text, double width) async {
      await tester.pumpWidget(
        app(
          Center(
            child: SizedBox(
              width: width,
              child: FitText(text, style: const TextStyle(fontSize: 14)),
            ),
          ),
        ),
      );
      final shown = find.byType(Text);
      final paragraph = tester.renderObject<RenderParagraph>(shown);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.getMinIntrinsicWidth(double.infinity), lessThanOrEqualTo(width));
      return tester.widget<Text>(shown);
    }

    // 試験の書体は、1文字の幅が文字の大きさと同じ
    expect((await show('short', 100)).style!.fontSize, 14);
    expect((await show('translation', 110)).style!.fontSize, 10);
    expect((await show('three words long', 100)).style!.fontSize, 10); // 2行に入るまで
  });

  // 狭い画面、横向き、大きな文字でも、はみ出さないことを確かめる
  for (final language in const ['ja', 'en', 'zh', 'fil', 'my', 'ar']) {
    for (final (size, scale) in [
      (const Size(320, 568), 1.0),
      (const Size(360, 740), 2.0),
      (const Size(740, 360), 1.3),
    ]) {
      testWidgets('声だけで聞く画面が、はみ出さない $language ${size.width}x${size.height} 文字$scale倍', (
        tester,
      ) async {
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final server = FakeServer(assist: true, voice: true, scenes: true)
          ..answer = '{"text":"${'冷却水ポンプの止め弁を閉めてください。' * 6}"}\n{"done":true}\n';
        final s = await settings(language: language, server: server), voice = FakeVoice();
        await s.refreshServerInfo();
        final screen = askAlone(s, FakePhoto((await tester.runAsync(halves))!), voice);
        await tester.pumpWidget(app(screen, language: language, textScale: scale));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'waiting');
        final note = find.text(lookupStrings(screenLocale(language)).handsFreeNote);
        expect(
          tester.renderObject<RenderParagraph>(note).didExceedMaxLines,
          isFalse,
          reason: '声をサーバーに送ることの説明を、途中で切らない',
        );
        for (final decision in ['{"ignored":true}', '{"photo":true}']) {
          server.spoken = '{"heard":"${'配電盤の遮断器はどれですか。' * 6}"}\n$decision\n{"done":true}\n';
          voice.say();
          await tester.pump();
          expect(tester.takeException(), isNull, reason: 'hearing');
          for (var i = 0; i < 4; i++) {
            await settle(tester);
          }
          expect(tester.takeException(), isNull, reason: decision);
        }
        expect(find.byType(AnswerCard), findsOneWidget);
        server.spokenError = 'assist_limit';
        voice.end();
        await tester.pumpAndSettle();
        voice.say();
        await settle(tester);
        expect(tester.takeException(), isNull, reason: 'limit');
      });

      testWidgets('はみ出さない $language ${size.width}x${size.height} 文字$scale倍', (tester) async {
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final choosing = await settings(language: language);
        await choosing.changeServer();
        final s = await settings(
          language: language,
          server: FakeServer(assist: true, scenes: true),
        );
        await s.refreshServerInfo();
        await s.setKeepRecording(true);
        await s.setKeepCaptions(true);
        const caption = Caption(
          id: '1',
          speaker: 'w',
          sourceLanguage: 'ja',
          language: 'en',
          source: '配電盤の遮断器を切ってから、冷却水ポンプの止め弁を閉めてください。',
          translation:
              'Turn off the circuit breaker in the distribution board, then close the stop valve.',
          translationFinal: true,
          terms: [Term('配電盤', 'distribution board'), Term('遮断器', 'circuit breaker')],
        );
        const missed = Caption(
          id: '2',
          speaker: 'w',
          sourceLanguage: 'ja',
          language: 'en',
          source: 'えーと',
          translation: '',
          translationFinal: false,
          missed: true,
        );
        final still = (await tester.runAsync(halves))!;
        for (final screen in [
          Scaffold(
            body: AskSheet(
              link: ServerLink((_) async => true),
              language: 'ja',
              capture: () async => still.clone(),
              ask: (_, _) => const Stream.empty(),
            ),
          ),
          Scaffold(
            body: AskSheet(
              link: ServerLink((_) async => true),
              key: const Key('failed'),
              language: 'ja',
              capture: () async => throw StateError('no video'),
              ask: (_, _) => const Stream.empty(),
            ),
          ),
          for (final reason in EndReason.values)
            Scaffold(
              body: CallEnded(
                reason: reason,
                inHistory: true,
                onRetry: () {},
                onHistory: () {},
                onBack: () {},
              ),
            ),
          Scaffold(
            body: AskSheet(
              link: ServerLink((_) async => true),
              key: const Key('alone'),
              language: 'ja',
              capture: () async => still.clone(),
              ask: (_, _) => const Stream.empty(),
              alone: true,
            ),
          ),
          Scaffold(
            body: AskSheet(
              link: ServerLink((_) async => true),
              key: const Key('voice'),
              language: 'ja',
              capture: () async => still.clone(),
              ask: (_, _) => const Stream.empty(),
              alone: true,
              voice: AskVoice(
                input: FakeVoice().input,
                output: FakeVoice().output,
                hear: (_) async => '',
                settings: s,
              ),
            ),
          ),
          askAlone(s, FakePhoto(still)),
          askAlone(s, FakePhoto(still)..denied = true),
          HomeScreen(settings: s),
          SettingsScreen(settings: s),
          SignInScreen(settings: s),
          SignInScreen(key: const Key('choosing'), settings: choosing),
          JoinOrganizationScreen(settings: s),
          HistoryScreen(settings: s),
          HistoryDetailScreen(settings: s, id: 'b_1'),
          Scaffold(
            body: LanguageList(
              recent: const ['pt-BR', 'ja'],
              all: languages.keys,
              selected: language,
            ),
          ),
          Scaffold(
            body: RetentionChips(
              retention: s.retention,
              recordingAvailable: true,
              onChanged: (_) {},
            ),
          ),
          Scaffold(
            body: ListView(
              children: const [
                CaptionTile(caption: caption, mine: false),
                CaptionTile(caption: caption, mine: true),
                CaptionTile(caption: missed, mine: false),
                CaptionTile(caption: missed, mine: true),
              ],
            ),
          ),
          Scaffold(
            body: ListView(
              children: [
                for (final mic in MicState.values)
                  for (final (heard, again) in const [(false, false), (true, false), (false, true)])
                    MicStatus(mic: mic, heard: heard, again: again),
              ],
            ),
          ),
        ]) {
          await tester.pumpWidget(app(screen, language: language, textScale: scale));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '${screen.runtimeType}');
          if (find.byIcon(Icons.mic).evaluate().isNotEmpty) {
            await tester.tap(find.byIcon(Icons.mic).last); // 話している間も、はみ出さない
            await tester.pump();
            await tester.pump();
            expect(find.byIcon(Icons.stop), findsOneWidget);
            expect(tester.takeException(), isNull, reason: 'speaking');
          }
        }
      });
    }
  }
}
