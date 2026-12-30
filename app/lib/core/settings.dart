import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';
import 'languages.dart';
import 'server_link.dart';
import 'session.dart';

/// サーバーを動かしている場所。URLは場所ごとに覚えるので、入れ直さずに切り替えられる。
enum ServerPlace { cloud, local }

/// 最初のURL。配るアプリでは、ビルドのときに `--dart-define=CLOUD_API_URL=https://…` で入れておける。
const _defaultUrls = {
  ServerPlace.cloud: String.fromEnvironment('CLOUD_API_URL'),
  ServerPlace.local: String.fromEnvironment('LOCAL_API_URL', defaultValue: 'http://127.0.0.1:8000'),
};

extension on ServerPlace {
  String get _key => '${name}_url';
}

/// 選べる保存期間（日）。nullは自動では消さない。
const retentionDays = <int?>[7, 30, 90, 180, 365, 1095, null];
const _defaultDays = 30;

/// 端末に保存する設定とログイン状態。トークンだけは [TokenVault] に保管する。
class Settings extends ChangeNotifier {
  Settings._(this._prefs, this._session, this._auth, this._http);

  static Future<Settings> load({
    TokenVault? vault,
    EntraAuth auth = const EntraAuth(),
    http.Client? client,
    Stream<Object?>? network,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final storage = vault ?? TokenVault(prefs);
    await prefs.remove('token'); // 以前の版が保存していたもの
    if (prefs.getString('api_url') case final old?) {
      // 以前の版は、接続先を1つだけ覚えていた
      final place = old.startsWith('https://') ? ServerPlace.cloud : ServerPlace.local;
      await prefs.setString(place._key, old);
      await prefs.setString('server', place.name);
      await prefs.remove('api_url');
    }
    final settings = Settings._(
      prefs,
      SessionKeeper(storage, auth, await storage.read()),
      auth,
      client ?? http.Client(),
    );
    if (network != null) settings.link.watch(network);
    if (settings.signedIn) unawaited(settings.refreshServerInfo());
    return settings;
  }

  final SharedPreferences _prefs;
  final SessionKeeper _session;
  final EntraAuth _auth;
  final http.Client _http;
  bool _recordingAvailable = false;
  bool _choosingServer = false;
  bool _mustSignIn = false;
  int _attempts = 0;
  List<Scene> _scenes = const [];
  Set<String>? _languages;

  /// いまの接続先に届くか。
  late final link = ServerLink(_reach)..addListener(_onLink);
  bool _wasOffline = false;

  Future<bool> _reach(Duration patience) async {
    if (!signedIn) return true; // サインインの画面は、自分で失敗を知らせる
    try {
      await ApiClient(baseUrl: apiUrl, client: _http).info(patience: patience);
    } on ApiException catch (error) {
      return error.code != 'offline';
    }
    return true;
  }

  /// 圏外で起動したときに分からなかった、場面や録画の可否などを取り直す。
  void _onLink() {
    if (_wasOffline && !link.offline) unawaited(refreshServerInfo());
    _wasOffline = link.offline;
  }

  /// いまの接続先。
  ServerPlace get server =>
      ServerPlace.values.asNameMap()[_prefs.getString('server')] ??
      (urlOf(ServerPlace.cloud).isEmpty ? ServerPlace.local : ServerPlace.cloud);

  /// 前回つないだURL。クラウドのURLをまだ入れていなければ空文字。
  String urlOf(ServerPlace place) => _prefs.getString(place._key) ?? _defaultUrls[place]!;
  String get apiUrl => urlOf(server);

  /// 接続先を選び直すために、サインアウトしたところか。
  bool get choosingServer => _choosingServer;
  String? get name => _prefs.getString('name');
  String? get userId => _prefs.getString('user_id');
  bool get signedIn => _session.signedIn && userId != null;

  /// サインインの期限が切れている。通話を途中で切らないよう、勝手にはサインアウトしない。
  bool get mustSignIn => _mustSignIn;

  /// 所属する会社の名前。開発用のログインでは空文字。
  String? get organization => _prefs.getString('organization');
  bool get needsOrganization => organization == null;

  /// 自分が話し、聞く言語。最初はスマートフォンの言語に合わせる。
  String get language {
    final chosen = _prefs.getString('language') ?? languageFor(PlatformDispatcher.instance.locale);
    return selectableLanguages.contains(chosen) ? chosen : 'en';
  }

  /// 接続先のサーバーで使える言語。つなぐまでは、すべて選べる。
  Iterable<String> get selectableLanguages =>
      languages.keys.where((code) => _languages?.contains(code) ?? true);

  /// 最近選んだ言語。先頭が、いまの言語。
  List<String> get recentLanguages => {
    language,
    ...?_prefs.getStringList('recent_languages'),
  }.where(selectableLanguages.contains).take(5).toList();

  /// ボタンを押している間だけ話す。
  bool get pushToTalk => _prefs.getBool('push_to_talk') ?? false;

  /// スピーカーで聞いているとき、翻訳音声の再生中はマイクを止める。
  /// ブラウザは自分が出した音をマイクから取り除けるので、最初は止めない。
  bool get holdMicWhilePlaying => _prefs.getBool('hold_mic') ?? !kIsWeb;

  /// 外部の小型ディスプレイに送る文字を、画面上で確認する。
  bool get showCompactPreview => _prefs.getBool('compact_preview') ?? false;

  /// サーバーに録画の保存先があるか。
  bool get recordingAvailable => _recordingAvailable;

  /// 通話をせずに、写真についてAIに聞けるか。
  bool get canAskAlone => _prefs.getBool('assist') ?? false;

  /// その質問を声でして、答えを声で聞けるか。
  bool get canAskByVoice => _prefs.getBool('assist_voice') ?? false;

  /// AIの答えを読み上げる。
  bool get readAloud => _prefs.getBool('read_aloud') ?? true;

  /// 「1人で聞く」を開いたら、マイクを入れて、声だけで使えるようにする。
  bool get handsFree => _prefs.getBool('hands_free') ?? true;

  /// 配信を始める前に選べる、作業の場面。
  List<Scene> get scenes => _scenes;

  /// 前回選んだ場面。サーバーからなくなっていれば、選んでいないことにする。
  String? get scene {
    final saved = _prefs.getString('scene');
    return _scenes.any((s) => s.id == saved) ? saved : null;
  }

  /// 配信を始めるときに残すもの。配信ごとに、始める前の画面でも変えられる。
  Retention get retention => Retention(
    recording: _recordingAvailable && (_prefs.getBool('keep_recording') ?? false),
    recordingDays: _days('recording_days'),
    captions: _prefs.getBool('keep_captions') ?? false,
    captionsDays: _days('captions_days'),
  );

  int? _days(String key) => switch (_prefs.getInt(key) ?? _defaultDays) {
    0 => null,
    final days => days,
  };

  ApiClient get api => ApiClient(
    baseUrl: apiUrl,
    token: _session.token,
    onSignInRequired: () {
      if (_mustSignIn) return;
      _mustSignIn = true;
      notifyListeners();
    },
    onReach: link.report,
    isReachable: link.check,
    client: _http,
  );

  // ---- サインイン ----

  static String _normalize(String url) => url.trim().replaceFirst(RegExp(r'/+$'), '');

  /// サーバーに合ったサインインの方法を調べ、接続先として覚える。
  ///
  /// 応答を待つ間に別の接続先を選んだときは、結果を捨ててnullを返す。
  Future<ServerInfo?> connect(ServerPlace place, String apiUrl) async {
    final attempt = ++_attempts, url = _normalize(apiUrl);
    final ServerInfo info;
    try {
      // インターネットを通るので、コードや会話の情報を暗号化せずに送らない
      if (place == ServerPlace.cloud && !url.startsWith('https://')) {
        throw const ApiException('https_required');
      }
      info = await ApiClient(baseUrl: url, client: _http).info();
    } on ApiException {
      if (attempt != _attempts) return null;
      rethrow;
    }
    if (attempt != _attempts) return null;
    await _prefs.setString(place._key, url);
    await _prefs.setString('server', place.name);
    _choosingServer = false;
    _recordingAvailable = info.recordingAvailable;
    _scenes = info.scenes;
    _languages = info.languages;
    return info;
  }

  /// 応答を待っている接続をやめる。
  void cancelConnecting() => _attempts++;

  Future<void> refreshServerInfo() async {
    final url = apiUrl;
    try {
      final info = await api.info();
      if (apiUrl != url) return; // 待つ間に、接続先を替えた
      _recordingAvailable = info.recordingAvailable;
      _scenes = info.scenes;
      _languages = info.languages;
      notifyListeners();
      if (!signedIn || needsOrganization) return;
      final me = await api.me(); // 会社ごとに、後から変わることがある
      if (apiUrl != url || userId != me.userId) return;
      if (me.assist != canAskAlone) await _set(() => _prefs.setBool('assist', me.assist));
      if (me.voice != canAskByVoice) await _set(() => _prefs.setBool('assist_voice', me.voice));
    } on ApiException catch (error) {
      debugPrint('could not get the server info: $error');
    }
  }

  Future<void> signInWithCode({required String accessCode, required String name}) async {
    final token = await ApiClient(
      baseUrl: apiUrl,
      client: _http,
    ).signIn(accessCode: accessCode, name: name);
    await _signedIn(Tokens(access: token));
  }

  /// 途中でやめたときは、何も変えない。
  Future<void> signInWithEntra(EntraLogin login) async {
    final tokens = await _auth.signIn(login);
    if (tokens != null) await _signedIn(tokens);
  }

  Future<void> _signedIn(Tokens tokens) async {
    final me = await ApiClient(
      baseUrl: apiUrl,
      token: () async => tokens.access,
      client: _http,
    ).me();
    await _session.set(tokens);
    _mustSignIn = false;
    await _saveMe(me);
  }

  Future<void> joinOrganization({required String invite, required String name}) async {
    try {
      await api.joinOrganization(invite: invite, name: name);
    } on ApiException catch (error) {
      if (error.code != 'already_member') rethrow; // 応答が届かず、もう一度押した場合
    }
    await _saveMe(await api.me());
  }

  Future<void> _saveMe(Me me) async {
    await _prefs.setString('user_id', me.userId);
    await _prefs.setString('name', me.name);
    final organization = me.organization;
    await (organization == null
        ? _prefs.remove('organization')
        : _prefs.setString('organization', organization));
    await _prefs.setBool('assist', me.assist);
    await _prefs.setBool('assist_voice', me.voice);
    notifyListeners();
  }

  Future<void> signOut() async {
    await _session.set(null);
    // 端末のトークンを消せなくても、次に開いたときに、サインインしたままにしない
    await _prefs.remove('user_id');
    _mustSignIn = false;
    link.report(reached: true); // 前の接続先の知らせを、残さない
    notifyListeners();
  }

  /// サインインの情報はサーバーごとに違うので、サインアウトしてから選び直す。
  Future<void> changeServer() {
    _choosingServer = true;
    return signOut();
  }

  // ---- 設定の変更 ----

  Future<void> setKeepRecording(bool value) => _set(() => _prefs.setBool('keep_recording', value));
  Future<void> setRecordingDays(int? days) =>
      _set(() => _prefs.setInt('recording_days', days ?? 0));
  Future<void> setKeepCaptions(bool value) => _set(() => _prefs.setBool('keep_captions', value));
  Future<void> setCaptionsDays(int? days) => _set(() => _prefs.setInt('captions_days', days ?? 0));
  Future<void> setReadAloud(bool value) => _set(() => _prefs.setBool('read_aloud', value));
  Future<void> setHandsFree(bool value) => _set(() => _prefs.setBool('hands_free', value));
  Future<void> setScene(String? value) =>
      _set(() => value == null ? _prefs.remove('scene') : _prefs.setString('scene', value));
  Future<void> setLanguage(String value) => _set(() async {
    await _prefs.setStringList('recent_languages', [
      value,
      ...recentLanguages.where((code) => code != value),
    ]);
    return _prefs.setString('language', value);
  });
  Future<void> setPushToTalk(bool value) => _set(() => _prefs.setBool('push_to_talk', value));
  Future<void> setHoldMicWhilePlaying(bool value) => _set(() => _prefs.setBool('hold_mic', value));
  Future<void> setShowCompactPreview(bool value) =>
      _set(() => _prefs.setBool('compact_preview', value));

  Future<void> _set(Future<bool> Function() write) async {
    await write();
    notifyListeners();
  }
}
