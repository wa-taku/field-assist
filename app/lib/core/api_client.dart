import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Locale;

import 'package:http/http.dart' as http;

import '../call/caption.dart';

/// サーバーが返したエラー、または通信の失敗。
class ApiException implements Exception {
  const ApiException(this.code);

  /// サーバーのエラー名。通信できなかった場合は `offline`。
  final String code;

  @override
  String toString() => 'ApiException($code)';
}

/// Microsoft Entra External ID でのサインインに使う情報。秘密の値は含まない。
class EntraLogin {
  const EntraLogin({required this.discoveryUrl, required this.clientId, required this.scopes});

  factory EntraLogin.fromJson(Map<String, dynamic> json) => EntraLogin(
    discoveryUrl: json['discovery_url'] as String,
    clientId: json['client_id'] as String,
    scopes: (json['scopes'] as List<dynamic>).cast<String>(),
  );

  final String discoveryUrl;
  final String clientId;
  final List<String> scopes;

  Map<String, dynamic> toJson() => {
    'discovery_url': discoveryUrl,
    'client_id': clientId,
    'scopes': scopes,
  };
}

/// 作業の場面。選べるものと名前は、サーバーが決める。
class Scene {
  const Scene({required this.id, required this.names});

  factory Scene.fromJson(Map<String, dynamic> json) => Scene(
    id: json['id'] as String,
    names: (json['names'] as Map<String, dynamic>).cast<String, String>(),
  );

  final String id;
  final Map<String, String> names;

  /// 画面の言語での呼び名。
  String name(Locale screen) =>
      names[screen.toLanguageTag()] ?? names[screen.languageCode] ?? names['en'] ?? id;
}

/// 翻訳に伝える、この配信の背景。
class CallContext {
  const CallContext({this.scene, this.topic = ''});

  final String? scene;
  final String topic;
}

class ServerInfo {
  const ServerInfo({
    required this.entra,
    required this.recordingAvailable,
    this.scenes = const [],
    required this.languages,
  });

  /// nullなら、開発用のアクセスコードでサインインする。
  final EntraLogin? entra;
  final bool recordingAvailable;
  final List<Scene> scenes;

  /// 話す言語として選べるもの。
  final Set<String> languages;
}

class Me {
  const Me({
    required this.userId,
    required this.name,
    required this.organization,
    this.assist = false,
    this.voice = false,
  });

  final String userId;
  final String name;

  /// 所属する会社の名前。nullなら、招待コードの入力が必要。
  final String? organization;

  /// 通話をせずに、写真についてAIに質問できるか。
  final bool assist;

  /// その質問を声でして、答えを声で聞けるか。
  final bool voice;
}

/// 1つの質問と、その答え。
typedef Turn = ({String question, String answer});

/// AIの答えの一部。
class AnswerPart {
  const AnswerPart({
    this.text = '',
    this.sound,
    this.silent = false,
    this.heard,
    this.needsPhoto = false,
    this.ignored = false,
  });

  final String text;

  /// 1文を読み上げた声。WAVかMP3。
  final Uint8List? sound;

  /// 声を作れなかった。この後は、文字だけが届く。
  final bool silent;

  /// 声から聞き取った文。何も聞き取れなければ空。[ApiClient.askHandsFree] の最初にだけ届く。
  final String? heard;

  /// 答えるには写真が要る。撮って [ApiClient.askAlone] で聞き直す。
  final bool needsPhoto;

  /// AIへの質問ではなかった。答えは届かない。
  final bool ignored;
}

/// 録画と字幕を残すか、終了から何日残すか。日数がnullなら自動では消さない。
class Retention {
  const Retention({
    this.recording = false,
    this.recordingDays,
    this.captions = false,
    this.captionsDays,
  });

  final bool recording;
  final int? recordingDays;
  final bool captions;
  final int? captionsDays;

  Retention copyWith({bool? recording, bool? captions}) => Retention(
    recording: recording ?? this.recording,
    recordingDays: recordingDays,
    captions: captions ?? this.captions,
    captionsDays: captionsDays,
  );
}

/// 配信に接続するための情報。
class Connection {
  const Connection({
    required this.broadcastId,
    required this.isBroadcaster,
    required this.url,
    required this.token,
    required this.keepRecording,
    required this.keepCaptions,
    this.assist = false,
  });

  final String broadcastId;
  final bool isBroadcaster;
  final String url;
  final String token;
  final bool keepRecording;
  final bool keepCaptions;

  /// 映像の1枚について、AIに質問できるか。
  final bool assist;
}

class Broadcast {
  const Broadcast({
    required this.id,
    required this.broadcasterName,
    required this.language,
    required this.startedAt,
    required this.available,
    this.canTranslate = true,
    required this.keepRecording,
    required this.keepCaptions,
  });

  final String id;
  final String broadcasterName;
  final String language;
  final DateTime startedAt;

  /// falseなら、ほかの支援者が対応中。
  final bool available;

  /// falseなら、翻訳できる通話の数が上限に達している。同じ言語の人は入れる。
  final bool canTranslate;
  final bool keepRecording;
  final bool keepCaptions;
}

class Person {
  const Person({required this.id, required this.name, required this.language});

  final String id;
  final String name;
  final String language;
}

/// 録画か字幕が残っている、終わった通話。
class HistoryItem {
  const HistoryItem({
    required this.id,
    required this.startedAt,
    required this.endedAt,
    required this.people,
    required this.mine,
    required this.retention,
  });

  factory HistoryItem.fromJson(Map<String, dynamic> json) => HistoryItem(
    id: json['id'] as String,
    startedAt: DateTime.parse(json['started_at'] as String),
    endedAt: DateTime.parse(json['ended_at'] as String),
    people: [
      for (final p in (json['people'] as List<dynamic>).cast<Map<String, dynamic>>())
        Person(id: p['id'] as String, name: p['name'] as String, language: p['language'] as String),
    ],
    mine: json['mine'] as bool,
    retention: Retention(
      recording: json['has_recording'] as bool,
      recordingDays: json['recording_days'] as int?,
      captions: json['has_captions'] as bool,
      captionsDays: json['captions_days'] as int?,
    ),
  );

  final String id;
  final DateTime startedAt;
  final DateTime endedAt;
  final List<Person> people;

  /// 自分の配信なので、保存期間の変更と削除ができる。
  final bool mine;

  /// いま残っているものと、その保存期間。
  final Retention retention;
}

enum RecordingState { processing, saved, failed }

class Recording {
  const Recording({required this.state, required this.startedAt, required this.url});

  final RecordingState state;
  final DateTime startedAt;

  /// 再生用のURL。しばらくすると使えなくなる。
  final Uri? url;
}

/// 要約と作業報告の見出し。並び順のまま表示する。
enum ReportKind { done, finding, instruction, remaining, caution }

enum ReportState { working, saved, failed }

class ReportItem {
  const ReportItem({
    required this.kind,
    required this.texts,
    required this.captions,
    required this.unproven,
  });

  final ReportKind kind;

  /// 言語ごとの文。
  final Map<String, String> texts;

  /// もとになった字幕のID。
  final Set<String> captions;

  /// もとの字幕にない数値が入っている。
  final bool unproven;
}

/// AIが字幕から作った、通話の要約と作業報告。
class CallReport {
  const CallReport({
    required this.state,
    this.summary = const {},
    this.summaryUnproven = false,
    this.items = const [],
  });

  factory CallReport.fromJson(Map<String, dynamic> json) => CallReport(
    state: ReportState.values.byName(json['state'] as String),
    summary: (json['summary'] as Map<String, dynamic>).cast(),
    summaryUnproven: json['summary_unproven'] as bool,
    items: [
      for (final i in (json['items'] as List<dynamic>).cast<Map<String, dynamic>>())
        ReportItem(
          kind: ReportKind.values.byName(i['kind'] as String),
          texts: (i['texts'] as Map<String, dynamic>).cast(),
          captions: {...(i['captions'] as List<dynamic>).cast()},
          unproven: i['unproven'] as bool,
        ),
    ],
  );

  final ReportState state;

  /// 言語ごとの文。
  final Map<String, String> summary;
  final bool summaryUnproven;
  final List<ReportItem> items;
}

class HistoryDetail {
  const HistoryDetail({
    required this.item,
    required this.recordings,
    required this.captions,
    this.report,
  });

  final HistoryItem item;
  final List<Recording> recordings;
  final List<Caption> captions;

  /// nullなら、まだ作り始めていないか、作らない通話。
  final CallReport? report;
}

class ApiClient {
  ApiClient({
    required this.baseUrl,
    this.token,
    this.onSignInRequired,
    this.onReach,
    this.isReachable,
    http.Client? client,
  }) : _http = client ?? http.Client();

  /// 答えの続きを待つ時間。手元のPCで動かすAIは、答え始めるまでに数分かかることがある。
  static const _answerPatience = Duration(seconds: 320);

  /// 返事を待つ時間。
  static const _patience = Duration(seconds: 15);

  /// 写真や声を送り終えるまで待つ時間。
  static const _sendPatience = Duration(seconds: 30);

  final String baseUrl;

  /// 有効なトークンを返す関数。
  final Future<String> Function()? token;

  /// サインインの期限が切れていて、やり直すまで何もできない。
  final void Function()? onSignInRequired;

  /// サーバーから返事が来たか、来なかったかを、送るたびに伝える。
  final void Function({required bool reached})? onReach;

  /// サーバーに届くかを確かめる。返事が遅い間に使い、届かなければ、待たずに諦める。
  ///
  /// `sending` は、写真や声を送っているとき。
  final Future<bool> Function({bool sending})? isReachable;
  final http.Client _http;

  Future<ServerInfo> info({Duration patience = _patience}) async {
    final body = await _send(
      'GET',
      '/v1/info',
      (body) => body,
      authorized: false,
      patience: patience,
    );
    try {
      final login = body['login'] as Map<String, dynamic>;
      return ServerInfo(
        entra: login['type'] == 'entra' ? EntraLogin.fromJson(login) : null,
        recordingAvailable: body['recording_available'] as bool,
        scenes: [
          // 古いサーバーは、場面を返さない
          for (final s in body['scenes'] as List<dynamic>? ?? const [])
            Scene.fromJson(s as Map<String, dynamic>),
        ],
        // 古いサーバーは、一覧を返さない
        languages: {
          ...(body['languages'] as List<dynamic>? ?? const ['ja', 'en', 'zh']).cast(),
        },
      );
    } on Object {
      throw const ApiException('invalid_url'); // APIではない別のサーバーにつながっている
    }
  }

  /// 開発用のログイン。トークンを返す。
  Future<String> signIn({required String accessCode, required String name}) => _send(
    'POST',
    '/v1/sessions',
    (body) => body['token'] as String,
    body: {'access_code': accessCode, 'name': name},
    authorized: false,
  );

  Future<Me> me() => _send(
    'GET',
    '/v1/me',
    (body) => Me(
      userId: body['user_id'] as String,
      name: body['name'] as String,
      organization: body['organization'] as String?,
      assist: body['assist'] as bool? ?? false, // 古いサーバーは返さない
      voice: body['voice'] as bool? ?? false,
    ),
  );

  Future<void> joinOrganization({required String invite, required String name}) =>
      _tell('POST', '/v1/organization', {'invite': invite, 'name': name});

  Future<List<Broadcast>> broadcasts() => _send(
    'GET',
    '/v1/broadcasts',
    (body) => [
      for (final b in (body as List<dynamic>).cast<Map<String, dynamic>>())
        Broadcast(
          id: b['id'] as String,
          broadcasterName: b['broadcaster_name'] as String,
          language: b['language'] as String,
          startedAt: DateTime.parse(b['started_at'] as String),
          available: b['available'] as bool,
          canTranslate: b['can_translate'] as bool? ?? true, // 古いサーバーは返さない
          keepRecording: b['keep_recording'] as bool,
          keepCaptions: b['keep_captions'] as bool,
        ),
    ],
  );

  /// [portrait] は、端末を縦に持っているか。録画の向きに使う。
  Future<Connection> startBroadcast(
    String language, {
    Retention retention = const Retention(),
    bool portrait = false,
    CallContext about = const CallContext(),
  }) => _send(
    'POST',
    '/v1/broadcasts',
    _connection,
    body: {
      'language': language,
      'portrait': portrait,
      'keep_recording': retention.recording,
      'recording_days': retention.recordingDays,
      'keep_captions': retention.captions,
      'captions_days': retention.captionsDays,
      'scene': about.scene,
      'topic': about.topic,
    },
  );

  /// 配信に入る。通信が切れた後に入り直すときにも使う。
  Future<Connection> join(String broadcastId, String language) =>
      _send('POST', '/v1/broadcasts/$broadcastId/join', _connection, body: {'language': language});

  Future<void> leave(String broadcastId) => _tell('POST', '/v1/broadcasts/$broadcastId/leave');

  Future<void> end(String broadcastId) => _tell('POST', '/v1/broadcasts/$broadcastId/end');

  Future<List<HistoryItem>> history() => _send(
    'GET',
    '/v1/history',
    (body) => [
      for (final item in body as List<dynamic>) HistoryItem.fromJson(item as Map<String, dynamic>),
    ],
  );

  Future<HistoryDetail> historyDetail(String id) => _send(
    'GET',
    '/v1/history/$id',
    (body) => HistoryDetail(
      item: HistoryItem.fromJson(body as Map<String, dynamic>),
      recordings: [
        for (final r in (body['recordings'] as List<dynamic>).cast<Map<String, dynamic>>())
          Recording(
            state: RecordingState.values.byName(r['state'] as String),
            startedAt: DateTime.parse(r['started_at'] as String),
            url: r['url'] == null ? null : Uri.parse(r['url'] as String),
          ),
      ],
      captions: [
        for (final c in (body['captions'] as List<dynamic>).cast<Map<String, dynamic>>())
          Caption.fromJson(c),
      ],
      report: switch (body['report']) {
        final Map<String, dynamic> report => CallReport.fromJson(report),
        _ => null, // 古いサーバーは返さない
      },
    ),
  );

  /// 保存期間を変える。日数がnullなら自動では消さない。
  Future<void> setRecordingDays(String id, int? days) =>
      _tell('PATCH', '/v1/history/$id', {'recording_days': days});

  Future<void> setCaptionsDays(String id, int? days) =>
      _tell('PATCH', '/v1/history/$id', {'captions_days': days});

  Future<void> deleteHistory(String id) => _tell('DELETE', '/v1/history/$id');

  Connection _connection(dynamic body) => Connection(
    broadcastId: body['broadcast_id'] as String,
    isBroadcaster: body['role'] == 'broadcaster',
    url: body['livekit_url'] as String,
    token: body['token'] as String,
    keepRecording: body['keep_recording'] as bool,
    keepCaptions: body['keep_captions'] as bool,
    assist: body['assist'] as bool? ?? false, // 古いサーバーは返さない
  );

  /// 映像の1枚（JPEG）について、AIに質問する。答えは、できた分から届く。
  Stream<AnswerPart> ask(String id, {required Uint8List image, required String question}) =>
      _answer('/v1/broadcasts/$id/questions', {'image': base64Encode(image), 'question': question});

  /// 通話をせずに、写真1枚（JPEG）について、AIに質問する。[aloud] なら、答えの声も届く。
  Stream<AnswerPart> askAlone({
    required Uint8List image,
    required String question,
    required String language,
    String? scene,
    bool aloud = false,
    List<Turn> before = const [],
  }) => _answer('/v1/questions', {
    'image': base64Encode(image),
    'question': question,
    'language': language,
    'scene': scene,
    'aloud': aloud,
    'before': _turns(before),
  });

  /// 入れたままのマイクが拾った声に、AIが応じる。最初に [AnswerPart.heard] が届き、続けて、
  /// 写真が要るか、質問ではないか、写真なしの答えが届く。
  Stream<AnswerPart> askHandsFree({
    required Uint8List sound,
    required String language,
    String? scene,
    bool aloud = false,
    List<Turn> before = const [],
  }) => _answer('/v1/questions/spoken', {
    'sound': base64Encode(sound),
    'language': language,
    'scene': scene,
    'aloud': aloud,
    'before': _turns(before),
  });

  static List<Map<String, String>> _turns(List<Turn> before) => [
    for (final turn in before) {'question': turn.question, 'answer': turn.answer},
  ];

  /// 声の質問を文字にする。何も聞き取れなければ空。
  Future<String> hear({required Uint8List sound, required String language, String? scene}) => _send(
    'POST',
    '/v1/questions/voice',
    (body) => body['text'] as String,
    body: {'sound': base64Encode(sound), 'language': language, 'scene': scene},
    patience: _sendPatience,
  );

  Stream<AnswerPart> _answer(String path, Object question) async* {
    final abort = Completer<void>(), watch = _watch(abort, sending: true);
    try {
      final response = await _open(
        'POST',
        path,
        body: question,
        patience: _sendPatience,
        abort: abort,
      );
      if (response.statusCode >= 400) throw await _refusal(response);
      final lines = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .timeout(_answerPatience);
      await for (final line in lines) {
        final part = _understand(() => jsonDecode(line) as Map<String, dynamic>);
        if (part['error'] case final String code) throw ApiException(code);
        if (part['done'] == true) return;
        yield _understand(
          () => AnswerPart(
            text: part['text'] as String? ?? '',
            sound: switch (part['sound']) {
              final String sound => base64Decode(sound),
              _ => null,
            },
            silent: part['silent'] == true,
            heard: part['heard'] as String?,
            needsPhoto: part['photo'] == true,
            ignored: part['ignored'] == true,
          ),
        );
      }
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException('assist_timeout');
    } on Exception {
      throw _unreached();
    } finally {
      watch?.cancel();
    }
    throw _unreached(); // 答えの途中で切れた
  }

  /// 返事に中身がないもの。
  Future<void> _tell(String method, String path, [Object? body]) =>
      _send(method, path, (_) {}, body: body);

  /// 失敗は、どんなものでも [ApiException] にする。ほかの例外が漏れると、画面は待ったまま止まる。
  Future<T> _send<T>(
    String method,
    String path,
    T Function(dynamic body) read, {
    Object? body,
    bool authorized = true,
    Duration patience = _patience,
  }) async {
    final abort = Completer<void>(), watch = _watch(abort, sending: patience == _sendPatience);
    final String text;
    try {
      final response = await _open(
        method,
        path,
        body: body,
        authorized: authorized,
        patience: patience,
        abort: abort,
      );
      if (response.statusCode >= 400) throw await _refusal(response);
      text = await _textOf(response);
    } finally {
      watch?.cancel();
    }
    final dynamic decoded;
    try {
      decoded = text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      throw const ApiException('invalid_url'); // APIではない別のサーバーにつながっている
    }
    return _understand(() => read(decoded));
  }

  /// 返事が遅い間、サーバーに届くかを確かめ続ける。
  ///
  /// AIの答えのように、返事が遅いだけのこともあるので、待つ時間は短くできない。
  Timer? _watch(Completer<void> abort, {required bool sending}) => switch (isReachable) {
    null => null,
    final isReachable => Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (await isReachable(sending: sending) || !timer.isActive) return;
      timer.cancel();
      if (!abort.isCompleted) abort.complete();
    }),
  };

  /// 返事の残り。始まった後に通信が固まることもあるので、ここでも待つ時間を決める。
  Future<String> _textOf(http.StreamedResponse response) async {
    try {
      final bytes = await response.stream.toBytes().timeout(const Duration(seconds: 15));
      return utf8.decode(bytes, allowMalformed: true);
    } on Exception {
      throw _unreached();
    }
  }

  ApiException _unreached() {
    onReach?.call(reached: false);
    return const ApiException('offline');
  }

  Future<ApiException> _refusal(http.StreamedResponse response) async {
    final code = _errorCode(await _textOf(response)) ?? 'http_${response.statusCode}';
    if (code == 'sign_in_required') onSignInRequired?.call();
    return ApiException(code);
  }

  /// アプリとサーバーの版が離れていると、返事の形が想定と違うことがある。
  static T _understand<T>(T Function() read) {
    try {
      return read();
    } on Object {
      throw const ApiException('invalid_reply');
    }
  }

  Future<http.StreamedResponse> _open(
    String method,
    String path, {
    Object? body,
    bool authorized = true,
    Duration patience = _patience,
    required Completer<void> abort,
  }) async {
    final String? bearer;
    try {
      bearer = authorized ? await token?.call() : null;
    } on ApiException catch (error) {
      if (error.code == 'sign_in_required') onSignInRequired?.call();
      rethrow;
    }
    try {
      final request = http.AbortableRequest(
        method,
        Uri.parse('$baseUrl$path'),
        abortTrigger: abort.future,
      );
      if (bearer != null) request.headers['authorization'] = 'Bearer $bearer';
      if (body != null) {
        request.headers['content-type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      final response = await _http
          .send(request)
          .timeout(
            patience,
            onTimeout: () {
              // 残しておくと、ブラウザでは次の問い合わせがその後ろに並んで待たされる
              if (!abort.isCompleted) abort.complete();
              throw TimeoutException('no reply', patience);
            },
          );
      onReach?.call(reached: true);
      return response;
    } on FormatException {
      throw const ApiException('invalid_url');
    } on ArgumentError {
      throw const ApiException('invalid_url');
    } on Exception {
      throw _unreached(); // 時間切れ、切断、証明書の誤りなど
    }
  }

  static String? _errorCode(String text) {
    try {
      final detail = (jsonDecode(text) as Map<String, dynamic>)['detail'];
      return detail is String ? detail : null;
    } on Object {
      return null;
    }
  }
}
