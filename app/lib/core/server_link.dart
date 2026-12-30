import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api_client.dart';

/// 知らせの帯に、何ができないかを添えるための、いま使っている機能。
enum LinkUse {
  /// 配信も視聴も、まだ始めていない。
  none,

  /// AIに質問している。質問は預かって、後で送れる。
  asking,

  /// 通話している。通話の画面が、通話の接続に合わせて自分で知らせる。
  calling,
}

/// サーバーに届くか。
///
/// 端末がWi-Fiにつながっていても、その先が切れていることがある。端末の表示は、確かめるきっかけだけに使い、
/// サーバーから返事が来るかで決める。
class ServerLink extends ChangeNotifier {
  ServerLink(this._reach);

  /// 返事が来ればtrue。渡した時間だけ待ち、来なければ問い合わせを取り消す。
  final Future<bool> Function(Duration patience) _reach;

  /// 1回の確かめで、返事を待つ時間。
  static const _patience = Duration(seconds: 4);

  /// 写真や声を送っている間に待つ時間。遅い回線では、確かめる方も順番を待つ。
  static const _longPatience = Duration(seconds: 12);
  static const _interval = Duration(seconds: 3);

  /// 「つながりました」と出しておく時間。
  static const backTime = Duration(seconds: 4);

  /// 質問などを預かっておく時間と、送り直す回数。
  static const _keepTime = Duration(minutes: 10);
  static const _tries = 5;

  bool _offline = false, _disposed = false;
  bool _visible = true;
  LinkUse _use = LinkUse.none;
  Timer? _again, _back;
  Completer<void>? _online;
  StreamSubscription<Object?>? _network;

  /// 確かめるたびに増える。前の確かめの失敗が、後から届いても使わない。
  int _round = 0;

  bool get offline => _offline;

  /// つながり直した直後。
  bool get justBack => _back != null;

  /// 次につながり直したとき。いまつながっていても、すぐには終わらない。
  Future<void> get nextOnline => (_online ??= Completer()).future;

  LinkUse get use => _use;
  set use(LinkUse value) {
    if (_use == value) return;
    _use = value;
    scheduleMicrotask(_tell); // 画面を組み立てている途中で呼ばれる
  }

  /// アプリが見えているか。見えない間は、電池のために確かめるのを休む。通話中は続ける。
  set visible(bool value) {
    if (_visible == value) return;
    _visible = value;
    if (value) unawaited(_check());
  }

  /// [changes] は、Wi-Fiと携帯回線の切り替わりなど、端末の通信が変わったとき。
  void watch(Stream<Object?> changes) => _network = changes.listen(
    (_) => unawaited(_check()),
    onError: (Object error) => debugPrint('could not watch the network: $error'),
  );

  /// サーバーから返事が来たか、来なかった。
  void report({required bool reached}) {
    if (reached) {
      _round++;
      _set(offline: false);
    } else if (!_offline) {
      unawaited(check()); // 1回の失敗では決めない
    }
  }

  Future<bool>? _checking;

  /// 確かめて、届けばtrueを返す。確かめている途中なら、その結果を使う。
  Future<bool> check({bool sending = false}) =>
      _checking ?? _check(sending ? _longPatience : _patience);

  /// 端末の通信が変わったときなど、途中の結果が当てにならないときに、確かめ直す。
  Future<bool> _check([Duration patience = _patience]) {
    late final Future<bool> checking;
    checking = _ask(patience).whenComplete(() {
      if (_checking == checking) _checking = null;
    });
    return _checking = checking;
  }

  Future<bool> _ask(Duration patience) async {
    final round = ++_round;
    _again?.cancel();
    final reached = await _reach(patience).timeout(patience, onTimeout: () => false);
    if (!_disposed && (round == _round || reached)) _set(offline: !reached);
    return !_offline;
  }

  void _checkAgain() {
    if (_visible || _use == LinkUse.calling) unawaited(check());
  }

  void _set({required bool offline}) {
    if (_disposed) return;
    _again?.cancel();
    if (offline) _again = Timer.periodic(_interval, (_) => _checkAgain());
    if (_offline == offline) return;
    _offline = offline;
    _back?.cancel();
    _back = offline
        ? null
        : Timer(backTime, () {
            _back = null;
            _tell();
          });
    if (!offline) {
      _online?.complete();
      _online = null;
    }
    _tell();
  }

  /// 後で送ってもよいもの。届かなければ端末のメモリに預かり、つながったら送り直す。
  ///
  /// 預かっている間は [onWait] にtrueを渡し、送り直すときにfalseを渡す。途中まで届いた答えは、初めから
  /// 届き直す。受け取るのをやめれば、送らずに捨てる。
  Stream<T> keep<T>(Stream<T> Function() send, {required void Function(bool waiting) onWait}) {
    late final StreamController<T> out;
    StreamSubscription<T>? parts;
    Timer? limit;
    var tries = 0, over = false;

    void end([Object? error]) {
      if (over) return;
      over = true;
      limit?.cancel();
      if (error != null) out.addError(error);
      unawaited(out.close());
    }

    late final void Function() start;
    Future<void> later(ApiException error) async {
      if (++tries > _tries) return end(error);
      limit ??= Timer(_keepTime, () => end(error));
      onWait(true);
      final online = nextOnline;
      if (!_offline) await check();
      // サーバーには届くのに、送り切れなかった。続けて送らず、少し待つ
      await (_offline ? online : Future<void>.delayed(_interval));
      if (over) return;
      onWait(false);
      start();
    }

    start = () => parts = send().listen(
      out.add,
      onError: (Object error) =>
          error is ApiException && error.code == 'offline' ? later(error) : end(error),
      onDone: end,
      cancelOnError: true,
    );
    out = StreamController(
      sync: true, // 届いたものを、そのまま渡すだけ
      onListen: start,
      onCancel: () {
        if (over) return null; // 最後まで届いた。後片付けを待つと、終わりが届くのが遅れる
        over = true;
        limit?.cancel();
        return parts?.cancel();
      },
    );
    return out.stream;
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _again?.cancel();
    _back?.cancel();
    unawaited(_network?.cancel());
    super.dispose();
  }
}
