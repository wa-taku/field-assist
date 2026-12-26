import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// サーバーが返したエラー、または通信の失敗。
class ApiException implements Exception {
  const ApiException(this.code);

  /// サーバーのエラー名。通信できなかった場合は `offline`。
  final String code;

  @override
  String toString() => 'ApiException($code)';
}

class Session {
  const Session({required this.userId, required this.name, required this.token});

  final String userId;
  final String name;
  final String token;
}

/// 配信に接続するための情報。
class Connection {
  const Connection({
    required this.broadcastId,
    required this.isBroadcaster,
    required this.url,
    required this.token,
  });

  final String broadcastId;
  final bool isBroadcaster;
  final String url;
  final String token;
}

class Broadcast {
  const Broadcast({
    required this.id,
    required this.broadcasterName,
    required this.language,
    required this.startedAt,
    required this.available,
  });

  final String id;
  final String broadcasterName;
  final String language;
  final DateTime startedAt;

  /// falseなら、ほかの支援者が対応中。
  final bool available;
}

class ApiClient {
  ApiClient({required this.baseUrl, this.token, http.Client? client})
    : _http = client ?? http.Client();

  final String baseUrl;
  final String? token;
  final http.Client _http;

  Future<Session> signIn({required String accessCode, required String name}) async {
    final body = await _send('POST', '/v1/sessions', {'access_code': accessCode, 'name': name});
    return Session(
      userId: body['user_id'] as String,
      name: body['name'] as String,
      token: body['token'] as String,
    );
  }

  Future<List<Broadcast>> broadcasts() async {
    final body = await _send('GET', '/v1/broadcasts') as List<dynamic>;
    return [
      for (final b in body.cast<Map<String, dynamic>>())
        Broadcast(
          id: b['id'] as String,
          broadcasterName: b['broadcaster_name'] as String,
          language: b['language'] as String,
          startedAt: DateTime.parse(b['started_at'] as String),
          available: b['available'] as bool,
        ),
    ];
  }

  Future<Connection> startBroadcast(String language) async =>
      _connection(await _send('POST', '/v1/broadcasts', {'language': language}));

  /// 配信に入る。通信が切れた後に入り直すときにも使う。
  Future<Connection> join(String broadcastId, String language) async =>
      _connection(await _send('POST', '/v1/broadcasts/$broadcastId/join', {'language': language}));

  Future<void> leave(String broadcastId) => _send('POST', '/v1/broadcasts/$broadcastId/leave');

  Future<void> end(String broadcastId) => _send('POST', '/v1/broadcasts/$broadcastId/end');

  Connection _connection(dynamic body) => Connection(
    broadcastId: body['broadcast_id'] as String,
    isBroadcaster: body['role'] == 'broadcaster',
    url: body['livekit_url'] as String,
    token: body['token'] as String,
  );

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final http.Response response;
    try {
      final request = http.Request(method, Uri.parse('$baseUrl$path'));
      if (token != null) request.headers['authorization'] = 'Bearer $token';
      if (body != null) {
        request.headers['content-type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      response = await http.Response.fromStream(
        await _http.send(request).timeout(const Duration(seconds: 15)),
      );
    } on TimeoutException {
      throw const ApiException('offline');
    } on http.ClientException {
      throw const ApiException('offline');
    } on FormatException {
      throw const ApiException('invalid_url');
    } on ArgumentError {
      throw const ApiException('invalid_url');
    }
    final text = utf8.decode(response.bodyBytes, allowMalformed: true);
    if (response.statusCode >= 400) {
      throw ApiException(_errorCode(text) ?? 'http_${response.statusCode}');
    }
    try {
      return text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      throw const ApiException('invalid_url'); // APIではない別のサーバーにつながっている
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
