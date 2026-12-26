import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// 通話で使える言語。増やすときは、サーバーの設定と用語集も合わせて増やす。
const languages = {'ja': '日本語', 'en': 'English', 'zh': '中文'};

const _defaultApiUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://127.0.0.1:8000',
);

/// 端末に保存する設定とログイン状態。
///
/// 試作用のログインなので、トークンは通常の設定と同じ場所に置いている。
/// 本番のログインに替えるときは、OSの安全な保管場所に移す。
class Settings extends ChangeNotifier {
  Settings._(this._prefs);

  static Future<Settings> load() async => Settings._(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;

  String get apiUrl => _prefs.getString('api_url') ?? _defaultApiUrl;
  String? get name => _prefs.getString('name');
  String? get userId => _prefs.getString('user_id');
  bool get signedIn => _prefs.getString('token') != null;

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
  bool get holdMicWhilePlaying => _prefs.getBool('hold_mic') ?? true;

  /// 外部の小型ディスプレイに送る文字を、画面上で確認する。
  bool get showCompactPreview => _prefs.getBool('compact_preview') ?? false;

  ApiClient get api => ApiClient(baseUrl: apiUrl, token: _prefs.getString('token'));

  Future<void> signIn({
    required String apiUrl,
    required String accessCode,
    required String name,
  }) async {
    final url = apiUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final session = await ApiClient(baseUrl: url).signIn(accessCode: accessCode, name: name);
    await _prefs.setString('api_url', url);
    await _prefs.setString('user_id', session.userId);
    await _prefs.setString('name', session.name);
    await _prefs.setString('token', session.token);
    notifyListeners();
  }

  Future<void> signOut() async {
    await _prefs.remove('token');
    notifyListeners();
  }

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
