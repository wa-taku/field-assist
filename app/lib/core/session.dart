import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// サインイン中のトークン。
class Tokens {
  const Tokens({required this.access, this.refresh, this.expiresAt, this.login});

  factory Tokens.fromJson(Map<String, dynamic> json) => Tokens(
    access: json['access'] as String,
    refresh: json['refresh'] as String?,
    expiresAt: json['expires_at'] == null ? null : DateTime.parse(json['expires_at'] as String),
    login: json['login'] == null
        ? null
        : EntraLogin.fromJson(json['login'] as Map<String, dynamic>),
  );

  final String access;
  final String? refresh;

  /// nullなら、期限が切れても更新できない（開発用のログイン）。
  final DateTime? expiresAt;
  final EntraLogin? login;

  Map<String, dynamic> toJson() => {
    'access': access,
    'refresh': refresh,
    'expires_at': expiresAt?.toUtc().toIso8601String(),
    'login': login?.toJson(),
  };
}

/// トークンの保管場所。スマートフォンでは、OSの安全な保管場所を使う。
class TokenVault {
  const TokenVault(this._prefs);

  static const _key = 'session';
  static const _secure = FlutterSecureStorage(
    // 端末を移したときに、バックアップから復元されないようにする
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  final SharedPreferences _prefs;

  Future<Tokens?> read() async {
    try {
      final text = kIsWeb ? _prefs.getString(_key) : await _secure.read(key: _key);
      return text == null ? null : Tokens.fromJson(jsonDecode(text) as Map<String, dynamic>);
    } on Object catch (error) {
      // 読めなくなっていたら、サインインからやり直す
      debugPrint('could not read the session: $error');
      return null;
    }
  }

  Future<void> write(Tokens? tokens) async {
    if (kIsWeb) {
      await (tokens == null
          ? _prefs.remove(_key)
          : _prefs.setString(_key, jsonEncode(tokens.toJson())));
    } else if (tokens == null) {
      await _secure.delete(key: _key);
    } else {
      await _secure.write(key: _key, value: jsonEncode(tokens.toJson()));
    }
  }
}

/// Microsoft Entra External ID でのサインイン。OSのブラウザで、Microsoftの画面を開く。
class EntraAuth {
  const EntraAuth();

  /// Entraのアプリ登録に、同じ文字列をリダイレクトURIとして登録する。
  static const redirectUrl = 'com.example.remoteassist://auth';
  static const _appAuth = FlutterAppAuth();

  /// 途中でやめたときはnull。
  Future<Tokens?> signIn(EntraLogin login) async {
    if (kIsWeb) throw const ApiException('web_sign_in_unsupported');
    try {
      return _tokens(
        login,
        await _appAuth.authorizeAndExchangeCode(
          AuthorizationTokenRequest(
            login.clientId,
            redirectUrl,
            discoveryUrl: login.discoveryUrl,
            scopes: login.scopes,
            // 端末を共用しても、前の人のまま入ってしまわないようにする
            promptValues: const [Prompt.login],
          ),
        ),
      );
    } on FlutterAppAuthUserCancelledException {
      return null;
    } on Object catch (error) {
      debugPrint('could not sign in: $error');
      throw const ApiException('sign_in_failed');
    }
  }

  Future<Tokens> renew(Tokens old) async {
    final login = old.login!;
    try {
      return _tokens(
        login,
        await _appAuth.token(
          TokenRequest(
            login.clientId,
            redirectUrl,
            discoveryUrl: login.discoveryUrl,
            scopes: login.scopes,
            refreshToken: old.refresh,
          ),
        ),
        old.refresh,
      );
    } on FlutterAppAuthPlatformException catch (error) {
      // サインインが取り消された場合だけ、やり直しを求める。通信の失敗では求めない
      final code = error.platformErrorDetails.error;
      debugPrint('could not renew the session: $error');
      throw ApiException(
        code == FlutterAppAuthOAuthError.invalidGrant || code == 'interaction_required'
            ? 'sign_in_required'
            : 'offline',
      );
    } on Object catch (error) {
      debugPrint('could not renew the session: $error');
      throw const ApiException('sign_in_failed');
    }
  }

  static Tokens _tokens(EntraLogin login, TokenResponse response, [String? oldRefresh]) => Tokens(
    access: response.accessToken!,
    refresh: response.refreshToken ?? oldRefresh,
    expiresAt: response.accessTokenExpirationDateTime,
    login: login,
  );
}

/// 使えるトークンを渡す。期限が近ければ、先に更新する。
class SessionKeeper {
  SessionKeeper(this._vault, this._auth, this._tokens);

  static const _margin = Duration(minutes: 5);

  final TokenVault _vault;
  final EntraAuth _auth;
  Tokens? _tokens;
  Future<Tokens>? _renewing;

  bool get signedIn => _tokens != null;

  /// 端末に保存できなくても、アプリを開いている間は使える。
  Future<void> set(Tokens? tokens) async {
    _tokens = tokens;
    try {
      await _vault.write(tokens);
    } on Object catch (error) {
      debugPrint('could not keep the session: $error');
    }
  }

  Future<String> token() async {
    final tokens = _tokens;
    if (tokens == null) throw const ApiException('sign_in_required');
    final expiresAt = tokens.expiresAt;
    if (tokens.refresh == null ||
        expiresAt == null ||
        DateTime.now().isBefore(expiresAt.subtract(_margin))) {
      return tokens.access;
    }
    // 同時に何度も更新しない
    return (await (_renewing ??= _renew(tokens).whenComplete(() => _renewing = null))).access;
  }

  Future<Tokens> _renew(Tokens old) async {
    final fresh = await _auth.renew(old);
    if (identical(_tokens, old)) await set(fresh); // 待っている間にサインアウトしたら、戻さない
    return fresh;
  }
}
