import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';
import 'session.dart';

/// 通話で使える言語。増やすときは、サーバーの設定と用語集も合わせて増やす。
const languages = {'ja': '日本語', 'en': 'English', 'zh': '中文'};

const _defaultApiUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://127.0.0.1:8000',
);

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
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final storage = vault ?? TokenVault(prefs);
    await prefs.remove('token'); // 以前の版が保存していたもの
    final settings = Settings._(
      prefs,
      SessionKeeper(storage, auth, await storage.read()),
      auth,
      client ?? http.Client(),
    );
    if (settings.signedIn) unawaited(settings.refreshServerInfo());
    return settings;
  }

  final SharedPreferences _prefs;
  final SessionKeeper _session;
  final EntraAuth _auth;
  final http.Client _http;
  bool _recordingAvailable = false;
  List<Scene> _scenes = const [];

  String get apiUrl => _prefs.getString('api_url') ?? _defaultApiUrl;
  String? get name => _prefs.getString('name');
  String? get userId => _prefs.getString('user_id');
  bool get signedIn => _session.signedIn && userId != null;

  /// 所属する会社の名前。開発用のログインでは空文字。
  String? get organization => _prefs.getString('organization');
  bool get needsOrganization => organization == null;

  /// 自分が話し、聞く言語。最初はスマートフォンの言語に合わせる。
  String get language {
    final saved = _prefs.getString('language');
    if (saved != null) return saved;
    final device = PlatformDispatcher.instance.locale.languageCode;
    return languages.containsKey(device) ? device : 'en';
  }

  /// ボタンを押している間だけ話す。
  bool get pushToTalk => _prefs.getBool('push_to_talk') ?? false;

  /// スピーカーで聞いているとき、翻訳音声の再生中はマイクを止める。
  /// ブラウザは自分が出した音をマイクから取り除けるので、最初は止めない。
  bool get holdMicWhilePlaying => _prefs.getBool('hold_mic') ?? !kIsWeb;

  /// 外部の小型ディスプレイに送る文字を、画面上で確認する。
  bool get showCompactPreview => _prefs.getBool('compact_preview') ?? false;

  /// サーバーに録画の保存先があるか。
  bool get recordingAvailable => _recordingAvailable;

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

  ApiClient get api => ApiClient(baseUrl: apiUrl, token: _session.token, client: _http);

  // ---- サインイン ----

  static String _normalize(String url) => url.trim().replaceFirst(RegExp(r'/+$'), '');

  /// サーバーに合ったサインインの方法を調べる。
  Future<ServerInfo> connect(String apiUrl) async {
    final url = _normalize(apiUrl);
    final info = await ApiClient(baseUrl: url, client: _http).info();
    await _prefs.setString('api_url', url);
    _recordingAvailable = info.recordingAvailable;
    _scenes = info.scenes;
    return info;
  }

  Future<void> refreshServerInfo() async {
    try {
      final info = await api.info();
      _recordingAvailable = info.recordingAvailable;
      _scenes = info.scenes;
      notifyListeners();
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
    notifyListeners();
  }

  Future<void> signOut() async {
    await _session.set(null);
    notifyListeners();
  }

  // ---- 設定の変更 ----

  Future<void> setKeepRecording(bool value) => _set(() => _prefs.setBool('keep_recording', value));
  Future<void> setRecordingDays(int? days) =>
      _set(() => _prefs.setInt('recording_days', days ?? 0));
  Future<void> setKeepCaptions(bool value) => _set(() => _prefs.setBool('keep_captions', value));
  Future<void> setCaptionsDays(int? days) => _set(() => _prefs.setInt('captions_days', days ?? 0));
  Future<void> setScene(String? value) =>
      _set(() => value == null ? _prefs.remove('scene') : _prefs.setString('scene', value));
  Future<void> setLanguage(String value) => _set(() => _prefs.setString('language', value));
  Future<void> setPushToTalk(bool value) => _set(() => _prefs.setBool('push_to_talk', value));
  Future<void> setHoldMicWhilePlaying(bool value) => _set(() => _prefs.setBool('hold_mic', value));
  Future<void> setShowCompactPreview(bool value) =>
      _set(() => _prefs.setBool('compact_preview', value));

  Future<void> _set(Future<bool> Function() write) async {
    await write();
    notifyListeners();
  }
}
