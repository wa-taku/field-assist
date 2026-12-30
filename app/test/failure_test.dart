// サーバーや通信がおかしいときに、アプリが止まらず、理由を画面に出せるかを確かめる。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:remote_assist/core/api_client.dart';

typedef Reply = Future<http.StreamedResponse> Function();

class _Client extends http.BaseClient {
  _Client(this.reply);

  final Reply reply;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => reply();
}

Reply _body(int status, List<int> bytes) =>
    () async => http.StreamedResponse(Stream.value(bytes), status);

Reply _text(int status, String text) => _body(status, utf8.encode(text));

Reply _fails(Object error) =>
    () async => throw error;

/// 返事が始まった後に、途中でおかしくなる。
Reply _breaks(Object error) =>
    () async => http.StreamedResponse(
      Stream.fromFutures([Future.value(utf8.encode('[')), Future.error(error)]),
      200,
    );

/// 何も届かず、終わりもしない。
Stream<List<int>> _stuck() => StreamController<List<int>>(onCancel: () async {}).stream;

const _html = '<html><body>Sign in to the Wi-Fi</body></html>';

/// サーバーから返りうる、おかしな返事。
final replies = <String, Reply>{
  '500': _text(500, 'Internal Server Error'),
  '503': _text(503, '{"detail":"server_unavailable"}'),
  '502のHTML': _text(502, _html),
  '入力の誤り': _text(422, '{"detail":[{"loc":["body"],"msg":"x"}]}'),
  '無線LANのログイン画面': _text(200, _html),
  '空': _text(200, ''),
  'null': _text(200, 'null'),
  '数': _text(200, '3'),
  '空の組': _text(200, '{}'),
  '空の組の一覧': _text(200, '[{}]'),
  '型の違う一覧': _text(200, '["a", 1, null]'),
  '途中で終わるJSON': _text(200, '[{"id":"b_1","broadcaster_na'),
  '文字でないもの': _body(200, [0xff, 0xfe, 0x00, 0x80]),
  '接続できない': _fails(http.ClientException('refused')),
  '証明書の誤り': _fails(const HandshakeException('CERTIFICATE_VERIFY_FAILED')),
  '途中で切れる': _breaks(http.ClientException('closed')),
  '途中で暗号化の誤り': _breaks(const TlsException('bad record')),
};

final calls = <String, Future<Object?> Function(ApiClient)>{
  '接続先の確認': (api) => api.info(),
  'サインイン': (api) => api.signIn(accessCode: 'x', name: 'y'),
  '本人': (api) => api.me(),
  '一覧': (api) => api.broadcasts(),
  '配信の開始': (api) => api.startBroadcast('ja'),
  '入室': (api) => api.join('b_1', 'ja'),
  '履歴': (api) => api.history(),
  '履歴の詳細': (api) => api.historyDetail('b_1'),
  '声の質問': (api) => api.hear(sound: Uint8List(2), language: 'ja'),
  'AIへの質問': (api) => api.ask('b_1', image: Uint8List(3), question: 'x').toList(),
};

void main() {
  for (final MapEntry(key: name, value: call) in calls.entries) {
    test('$name: どんな返事でも、画面に出せるエラーになる', () async {
      final leaked = <String>[];
      for (final MapEntry(key: kind, value: reply) in replies.entries) {
        try {
          await call(ApiClient(baseUrl: 'https://api.test', client: _Client(reply)));
          if (kind != '空の組の一覧') leaked.add('$kind → 成功した');
        } on ApiException {
          // 画面が受け取って、文にする
        } on Object catch (error) {
          leaked.add('$kind → ${error.runtimeType}');
        }
      }
      expect(leaked, isEmpty);
    });

    test('$name: 返事が始まってから固まっても、いつまでも待たない', () {
      fakeAsync((time) {
        for (final reply in <Reply>[
          () => Completer<http.StreamedResponse>().future,
          () async => http.StreamedResponse(_stuck(), 200),
          () async => http.StreamedResponse(_stuck(), 500),
        ]) {
          Object? error;
          Future<void> run() async {
            try {
              await call(ApiClient(baseUrl: 'https://api.test', client: _Client(reply)));
            } on Object catch (e) {
              error = e;
            }
          }

          unawaited(run());
          time.elapse(const Duration(minutes: 6));
          expect(error, isA<ApiException>());
        }
      });
    });
  }

  test('返事を諦めた問い合わせは、取り消す', () {
    fakeAsync((time) {
      http.BaseRequest? sent;
      var aborted = false;
      final client = _Catch((request) {
        sent = request;
        unawaited((request as http.Abortable).abortTrigger!.then((_) => aborted = true));
      });
      final info = ApiClient(
        baseUrl: 'https://api.test',
        client: client,
      ).info(patience: const Duration(seconds: 4));
      unawaited(expectLater(info, throwsA(isA<ApiException>())));
      time.elapse(const Duration(seconds: 3));
      expect((sent?.url.path, aborted), ('/v1/info', false));
      time.elapse(const Duration(seconds: 1));
      expect(aborted, isTrue);
    });
  });

  test('返事が遅い間は届くかを確かめ、届かなければ待たずに諦める。届くなら待つ', () {
    fakeAsync((time) {
      for (final reachable in [true, false]) {
        var asked = 0, aborted = false;
        Object? error;
        final api = ApiClient(
          baseUrl: 'https://api.test',
          client: _Catch(
            (request) => (request as http.Abortable).abortTrigger!.then((_) => aborted = true),
          ),
          isReachable: ({sending = false}) async {
            expect(sending, isTrue); // 写真を送っているので、長めに待ってもらう
            asked++;
            return reachable;
          },
        );
        unawaited(
          api
              .ask('b_1', image: Uint8List(3), question: 'x')
              .toList()
              .then<void>((_) {}, onError: (Object e) => error = e),
        );
        time.elapse(const Duration(seconds: 2));
        expect(asked, 0); // すぐに返るなら、確かめない
        time.elapse(const Duration(seconds: 1));
        expect((asked, aborted), (1, !reachable));
        time.elapse(const Duration(seconds: 26));
        expect((asked, error), (reachable ? 9 : 1, null));
        time.elapse(const Duration(minutes: 1));
        expect(asked, reachable ? 10 : 1); // 諦めた後は、確かめない
      }
      expect(time.pendingTimers, isEmpty);
    });
  });
}

/// 送られた問い合わせを見せて、返事はしない。
class _Catch extends http.BaseClient {
  _Catch(this.onSend);

  final void Function(http.BaseRequest request) onSend;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    onSend(request);
    return Completer<http.StreamedResponse>().future;
  }
}
