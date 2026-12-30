// 圏外になったことと、戻ったことの判断。質問の預かり。画面の上の知らせ。
import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:remote_assist/core/api_client.dart';
import 'package:remote_assist/core/languages.dart';
import 'package:remote_assist/core/server_link.dart';
import 'package:remote_assist/devices/phone_alerts.dart';
import 'package:remote_assist/devices/tones.dart';
import 'package:remote_assist/l10n/delegates.dart';
import 'package:remote_assist/l10n/strings.dart';
import 'package:remote_assist/screens/link_frame.dart';
import 'package:remote_assist/screens/notice_bar.dart';

const offline = ApiException('offline');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// サーバーに届くかを [up] で決め、確かめた回数を数える。
  late bool up;
  late int asked;
  setUp(() => (up, asked) = (true, 0));
  ServerLink linked() => ServerLink((_) async {
    asked++;
    return up;
  });

  void timed(void Function(FakeAsync time, ServerLink link) body) => fakeAsync((time) {
    final link = linked();
    body(time, link);
    link.dispose();
    time.elapse(const Duration(minutes: 20));
    expect(time.pendingTimers, isEmpty);
  });

  test('1回の失敗では決めず、確かめてから圏外とし、つながると自分で戻る', () {
    timed((time, link) {
      link.report(reached: false); // サーバーには届く
      time.flushMicrotasks();
      expect((asked, link.offline), (1, false));
      up = false;
      link.report(reached: false);
      time.flushMicrotasks();
      expect((asked, link.offline, link.justBack), (2, true, false));
      link.report(reached: false); // 圏外と分かった後は、決まった間隔でだけ確かめる
      time.flushMicrotasks();
      expect(asked, 2);
      var back = false;
      unawaited(link.nextOnline.then((_) => back = true));
      time.elapse(const Duration(seconds: 7));
      expect((asked, back), (4, false));
      up = true;
      time.elapse(const Duration(seconds: 3));
      expect((link.offline, link.justBack, back), (false, true, true));
      time.elapse(ServerLink.backTime);
      expect(link.justBack, isFalse);
      time.elapse(const Duration(minutes: 5));
      expect(asked, 5); // つながっている間は、確かめない
    });
  });

  test('返事が来ないときも、待ち続けずに圏外とし、確かめ続ける', () {
    fakeAsync((time) {
      final replies = <Completer<bool>>[];
      final link = ServerLink((_) => (replies..add(Completer())).last.future);
      unawaited(link.check());
      time.elapse(const Duration(seconds: 3, milliseconds: 900));
      expect(link.offline, isFalse);
      time.elapse(const Duration(milliseconds: 100));
      expect((link.offline, replies.length), (true, 1));
      time.elapse(const Duration(seconds: 3));
      expect(replies.length, 2);
      replies.last.complete(true);
      time.flushMicrotasks();
      expect(link.offline, isFalse);
      link.dispose();
    });
  });

  test('確かめている途中でまた頼まれても、同じ結果を使う', () {
    fakeAsync((time) {
      final link = ServerLink((_) {
        asked++;
        return Completer<bool>().future;
      });
      // 返事の遅い問い合わせが、何度も頼む。前の結果を捨てると、いつまでも決まらない
      final slow = Timer.periodic(const Duration(seconds: 1), (_) => unawaited(link.check()));
      time.elapse(const Duration(milliseconds: 4900));
      expect((asked, link.offline), (1, false));
      time.elapse(const Duration(milliseconds: 100));
      expect((asked, link.offline), (1, true));
      slow.cancel();
      link.dispose();
      time.elapse(const Duration(seconds: 10));
    });
  });

  test('写真や声を送っている間は、確かめる返事を長めに待つ', () {
    fakeAsync((time) {
      final waits = <int>[];
      final link = ServerLink((patience) {
        waits.add(patience.inSeconds);
        return Completer<bool>().future;
      });
      unawaited(link.check(sending: true));
      time.elapse(const Duration(seconds: 11));
      expect((waits.join(','), link.offline), ('12', false));
      time.elapse(const Duration(seconds: 5));
      expect((waits.join(','), link.offline), ('12,4', true)); // 圏外と分かった後は、短く確かめる
      link.dispose();
      time.elapse(const Duration(seconds: 10));
    });
  });

  test('通信が切り替わった後は確かめ直し、前の返事は、つながった方だけ使う', () {
    fakeAsync((time) {
      final replies = <Completer<bool>>[], network = StreamController<Object?>(sync: true);
      final link = ServerLink((_) => (replies..add(Completer())).last.future)
        ..watch(network.stream);
      for (var i = 0; i < 3; i++) {
        network.add('mobile');
      }
      replies[0].complete(false);
      time.flushMicrotasks();
      expect(link.offline, isFalse);
      replies[2].complete(false);
      time.flushMicrotasks();
      expect(link.offline, isTrue);
      replies[1].complete(true);
      time.flushMicrotasks();
      expect(link.offline, isFalse);
      link.dispose();
    });
  });

  test('見えない間は確かめるのを休み、戻るとすぐ確かめる。通話中は続ける', () {
    timed((time, link) {
      up = false;
      unawaited(link.check());
      time.flushMicrotasks();
      link.visible = false;
      time.elapse(const Duration(minutes: 1));
      expect(asked, 1);
      link.use = LinkUse.calling;
      time.elapse(const Duration(seconds: 3));
      expect(asked, 2);
      link.use = LinkUse.none;
      up = true;
      link.visible = true;
      time.flushMicrotasks();
      expect((asked, link.offline), (3, false));
    });
  });

  test('端末の通信が変わると、すぐに確かめる', () {
    timed((time, link) {
      final network = StreamController<Object?>(sync: true);
      link.watch(network.stream);
      up = false;
      network.add('wifi'); // 端末がつながっていると言っていても、届かなければ圏外
      time.flushMicrotasks();
      expect(link.offline, isTrue);
      up = true;
      network.add('mobile');
      time.flushMicrotasks();
      expect(link.offline, isFalse);
      unawaited(network.close());
    });
  });

  group('質問の預かり', () {
    /// 送った回数と、受け取ったもの。
    late int sent;
    late List<Object> got;
    setUp(() => (sent, got) = (0, []));

    /// サーバーに届けば答え、届かなければ、[first] だけ届いて切れる。
    Stream<String> send({String? first}) async* {
      sent++;
      if (!up) {
        if (first != null) yield first;
        throw offline;
      }
      yield '答え';
    }

    StreamSubscription<String> ask(ServerLink link, {String? first}) => link
        .keep(() => send(first: first), onWait: got.add)
        .listen(got.add, onError: got.add, onDone: () => got.add('終わり'));

    test('圏外の間は預かり、つながったら初めから送る', () {
      timed((time, link) {
        up = false;
        ask(link, first: '途中');
        time.elapse(const Duration(minutes: 2));
        expect((sent, got.join(' ')), (1, '途中 true'));
        up = true;
        time.elapse(const Duration(seconds: 3));
        expect((sent, got.join(' ')), (2, '途中 true false 答え 終わり'));
      });
    });

    test('やめれば、つながっても送らない', () {
      timed((time, link) {
        up = false;
        final asking = ask(link);
        time.elapse(const Duration(seconds: 5));
        unawaited(asking.cancel());
        up = true;
        time.elapse(const Duration(minutes: 1));
        expect((sent, got.join(' ')), (1, 'true'));
      });
    });

    test('10分たつと諦める', () {
      timed((time, link) {
        up = false;
        ask(link);
        time.elapse(const Duration(minutes: 9, seconds: 59));
        expect(got, [true]);
        time.elapse(const Duration(seconds: 1));
        expect(got, [true, offline, '終わり']);
        up = true;
        time.elapse(const Duration(minutes: 1));
        expect(sent, 1);
      });
    });

    test('サーバーに届くのに送れなければ、間をあけて送り直し、5回で諦める', () {
      timed((time, link) {
        link
            .keep<String>(() {
              sent++;
              return Stream.error(offline);
            }, onWait: (_) {})
            .listen(got.add, onError: got.add);
        time.elapse(const Duration(seconds: 2));
        expect((sent, link.offline), (1, false));
        time.elapse(const Duration(minutes: 1));
        expect((sent, got.join(' ')), (6, '$offline'));
      });
    });

    test('通信のほかの失敗は、そのまま伝える', () {
      timed((time, link) {
        const limit = ApiException('assist_limit');
        link
            .keep<String>(() {
              sent++;
              return Stream.error(limit);
            }, onWait: got.add)
            .listen(got.add, onError: got.add);
        time.elapse(const Duration(minutes: 1));
        expect((sent, got.join(' ')), (1, '$limit'));
      });
    });
  });

  testWidgets('どの画面でも、上に圏外と出し、戻ると知らせて消える', (tester) async {
    final link = linked();
    late StateSetter redraw;
    late BuildContext page;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: localizationsDelegates,
        supportedLocales: Strings.supportedLocales,
        builder: (context, child) => LinkFrame(link: link, child: child!),
        home: StatefulBuilder(
          builder: (context, setState) {
            (page, redraw) = (context, setState);
            return Scaffold(appBar: AppBar(title: const Text('最初の画面')));
          },
        ),
      ),
    );
    redraw(() {});
    expect(find.byType(NoticeBar), findsNothing);
    final before = tester.getTopLeft(find.byType(AppBar)).dy;
    up = false;
    await link.check();
    await tester.pump();
    expect(find.text('オフラインです'), findsOneWidget);
    expect(find.textContaining('自動で戻ります'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('オフラインです')), findsOneWidget); // 読み上げでも分かる
    expect(find.bySemanticsLabel('最初の画面'), findsOneWidget);
    // 重ならずに、下がる
    expect(tester.getTopLeft(find.byType(AppBar)).dy, greaterThan(before));
    expect(
      tester.getBottomLeft(find.byType(NoticeBar)).dy,
      tester.getTopLeft(find.byType(AppBar)).dy,
    );
    unawaited(
      Navigator.of(page).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('次の画面'))),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('次の画面'), findsOneWidget);
    expect(find.text('オフラインです'), findsOneWidget);
    link.use = LinkUse.asking;
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('質問は預かり'), findsOneWidget);
    link.use = LinkUse.calling; // 通話の画面が、自分で知らせる
    await tester.pump();
    await tester.pump();
    expect(find.byType(NoticeBar), findsNothing);
    link.use = LinkUse.none;
    up = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('つながりました'), findsOneWidget);
    await tester.pump(ServerLink.backTime);
    await tester.pump();
    expect(find.byType(NoticeBar), findsNothing);
    link.dispose();
  });

  for (final (size, scale) in const [
    (Size(320, 568), 1.0),
    (Size(360, 640), 1.3),
    (Size(568, 320), 1.0),
    (Size(360, 740), 2.0),
  ]) {
    testWidgets('圏外の知らせは、78言語とも切れない ${size.width}x${size.height} 文字$scale倍', (tester) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final link = linked();
      up = false;
      await link.check();
      final cut = <String>[];
      for (final language in languages.keys) {
        for (final use in [LinkUse.none, LinkUse.asking]) {
          link.use = use;
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey((language, use)),
              locale: screenLocale(language),
              localizationsDelegates: localizationsDelegates,
              supportedLocales: Strings.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
                child: LinkFrame(link: link, child: child!),
              ),
              home: const Scaffold(),
            ),
          );
          await tester.pump();
          final error = tester.takeException();
          if (error != null) cut.add('$language $use: $error');
          final strings = lookupStrings(screenLocale(language));
          final hint = use == LinkUse.asking ? strings.offlineAskHint : strings.offlineHint;
          if (find.text(strings.offline).hitTestable().evaluate().isEmpty) {
            cut.add('$language: 題が見えない');
          }
          // 帯は画面の3割までで、入らない分は、帯の中で送って読む。文字2倍でなければ、そのまま読める
          final bar = tester.getRect(find.byType(LinkFrame)).height * 0.3;
          if (scale < 2 && tester.getRect(find.text(hint)).bottom > bar + 1) {
            cut.add('$language: 説明が下で切れる');
          }
          final icon = tester.getCenter(find.byIcon(Icons.cloud_off)).dx;
          if ((icon > size.width / 2) != languages[language]!.rtl) cut.add('$language: 絵の側が違う');
        }
      }
      expect(cut, isEmpty);
      link.dispose();
    });
  }

  test('合図は、切れたときと戻ったときで違う音を、OSの部品に渡す', () async {
    const channel = MethodChannel('remote_assist/alerts');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    PhoneAlerts()
      ..lost()
      ..back();
    await pumpEventQueue();
    final [lost, back] = calls.map((call) => call.arguments as Map<Object?, Object?>).toList();
    expect((lost['lost'], back['lost']), (true, false));
    expect(listEquals(lost['sound']! as Uint8List, back['sound']! as Uint8List), isFalse);
    // 鳴らせない端末でも、止まらない
    messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'x'));
    PhoneAlerts().lost();
    await pumpEventQueue();
  });

  test('合図の音は、音割れせず、最後に消える', () {
    final sound = tones([660, 440], milliseconds: 180);
    expect(String.fromCharCodes(sound.take(4)), 'RIFF');
    final wave = Int16List.sublistView(sound, 44).map((sample) => sample.abs()).toList();
    expect(wave.reduce((a, b) => a > b ? a : b), inInclusiveRange(2000, 32000));
    expect(wave.last, lessThan(300));
  });
}
