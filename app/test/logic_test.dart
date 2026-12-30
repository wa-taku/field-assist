import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:livekit_client/livekit_client.dart' show MediaDevice;
import 'package:remote_assist/call/audio_policy.dart';
import 'package:remote_assist/call/caption.dart';
import 'package:remote_assist/core/api_client.dart';
import 'package:remote_assist/core/languages.dart';
import 'package:remote_assist/devices/compact_text.dart';
import 'package:remote_assist/devices/devices.dart';
import 'package:remote_assist/devices/phone.dart';
import 'package:remote_assist/l10n/strings.dart';

MediaDevice device(String id, [String label = '', String? group]) =>
    MediaDevice(id, label, 'audiooutput', group);

Caption caption({
  String id = 'c1',
  String speaker = 'w',
  String language = 'en',
  String translation = 'Hello',
}) => Caption(
  id: id,
  speaker: speaker,
  sourceLanguage: 'ja',
  language: language,
  source: 'こんにちは',
  translation: translation,
  translationFinal: true,
);

void main() {
  test('端末の言語から、話す言語と画面の言語を決める', () {
    expect(
      [
        const Locale('ja', 'JP'),
        const Locale('zh', 'CN'),
        const Locale('zh', 'TW'),
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        const Locale('pt', 'PT'),
        const Locale('pt'),
        const Locale('nb', 'NO'),
        const Locale('tl'),
        const Locale('in'),
        const Locale('eo'), // 対応していない言語
      ].map(languageFor),
      ['ja', 'zh', 'zh-Hant', 'zh-Hant', 'pt-PT', 'pt-BR', 'no', 'fil', 'id', 'en'],
    );
  });

  test('選べるどの言語にも、画面の文言がある', () {
    expect({
      for (final code in languages.keys) screenLocale(code),
    }, Strings.supportedLocales.toSet());
  });

  test('どの言語の文言も、抜けがなく、差し込む値も日本語と同じ', () {
    final files = Directory('lib/l10n')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.arb'));
    Map<String, String> read(File file) => {
      for (final MapEntry(:key, :value)
          in (jsonDecode(file.readAsStringSync()) as Map<String, dynamic>).entries)
        if (!key.startsWith('@')) key: value as String,
    };
    Set<String> slots(String text) => {
      for (final m in RegExp(r'\{(\w+)[,}]').allMatches(text)) m[1]!,
    };
    final base = read(File('lib/l10n/app_ja.arb'));
    final wrong = <String>[];
    for (final file in files) {
      final name = file.uri.pathSegments.last, texts = read(file);
      for (final MapEntry(:key, :value) in base.entries) {
        final text = texts[key];
        if (text == null || text.trim().isEmpty) {
          wrong.add('$name: $key がない');
        } else if (slots(text).difference(slots(value)).isNotEmpty ||
            slots(value).difference(slots(text)).isNotEmpty) {
          wrong.add('$name: $key の差し込む値が違う');
        }
      }
      wrong.addAll([
        for (final key in texts.keys)
          if (!base.containsKey(key)) '$name: 使っていない $key',
      ]);
    }
    expect(files.length, greaterThanOrEqualTo(languages.length));
    expect(wrong, isEmpty);
  });

  test('iPhoneの許可の説明も、選べるどの言語にもある', () {
    final texts =
        jsonDecode(File('ios/Runner/InfoPlist.xcstrings').readAsStringSync())['strings'] as Map;
    // Appleの呼び方に合わせる
    final wanted = {
      for (final code in languages.keys)
        switch (code) {
          'zh' => 'zh-Hans',
          'no' => 'nb',
          _ => code,
        },
    };
    for (final MapEntry(:key, :value) in texts.entries) {
      if (key == 'CFBundleDisplayName') continue; // 名前は仮なので、日本語・英語・中国語だけ
      expect((value['localizations'] as Map).keys.toSet(), wanted, reason: key as String);
    }
    final info = File('ios/Runner/Info.plist').readAsStringSync();
    final listed = info.split('<key>CFBundleLocalizations</key>').last.split('</array>').first;
    expect({for (final m in RegExp('<string>(.+)</string>').allMatches(listed)) m[1]}, wanted);
  });

  test('文字や地域が違うだけなら、話し言葉は同じとみなす', () {
    expect(sameSpeech('zh', 'zh-Hant') && sameSpeech('pt-BR', 'pt-PT'), isTrue);
    expect(sameSpeech('ja', 'en') || sameSpeech(null, 'ja'), isFalse);
  });

  group('再生するトラック', () {
    final tracks = [
      const PeerTrack(sid: 'cam', role: TrackRole.camera, speaker: 'w'),
      const PeerTrack(sid: 'mic', role: TrackRole.microphone, speaker: 'w'),
      PeerTrack.translation('w-en', 'tr|w|en')!,
      PeerTrack.translation('w-zh', 'tr|w|zh')!,
      PeerTrack.translation('me-ja', 'tr|me|ja')!,
      PeerTrack.translation('me-en', 'tr|me|en')!,
    ];
    Set<String> receive({String language = 'en', bool translate = true}) =>
        tracksToPlay(me: 'me', language: language, translate: translate, tracks: tracks);

    test('訳があれば訳だけを聞き、原音と自分の声の訳は聞かない', () => expect(receive(), {'cam', 'w-en'}));
    test('翻訳を切ると原音に戻る', () => expect(receive(translate: false), {'cam', 'mic'}));
    test('自分の言語への訳がなければ原音を聞く', () => expect(receive(language: 'ja'), {'cam', 'mic'}));
    test('翻訳以外の名前は無視する', () => expect(PeerTrack.translation('x', 'roomio_audio'), isNull));
  });

  group('マイク', () {
    MicState state({
      bool muted = false,
      bool pushToTalk = false,
      bool pressed = false,
      bool playing = true,
      bool speaker = true,
      bool hold = true,
      bool talkingOver = false,
    }) => micState(
      muted: muted,
      pushToTalk: pushToTalk,
      pressed: pressed,
      translationPlaying: playing,
      speakerReachesMic: speaker,
      holdWhilePlaying: hold,
      talkingOver: talkingOver,
    );

    test('スピーカーで訳を再生している間は止める', () => expect(state(), MicState.held));
    test('話している途中なら、訳が流れ始めても止めない', () {
      expect(state(talkingOver: true), MicState.open);
      expect(state(talkingOver: true, muted: true), MicState.muted);
    });
    test('再生が終われば話せる', () => expect(state(playing: false), MicState.open));
    test('イヤホンなら止めない', () => expect(state(speaker: false), MicState.open));
    test('設定で切れる', () => expect(state(hold: false), MicState.open));
    test('自分で止めたら、ほかの条件によらず止まる', () {
      expect(state(muted: true, pushToTalk: true, pressed: true), MicState.muted);
    });
    test('押している間は、再生中でも話せる', () {
      expect(state(pushToTalk: true), MicState.waitingForPress);
      expect(state(pushToTalk: true, pressed: true), MicState.open);
    });
  });

  group('字幕', () {
    test('エージェントの形式を読み取る', () {
      final parsed = Caption.parse(
        utf8.encode(
          '{"v":1,"id":"a-1","speaker":"w","source_language":"ja","language":"en",'
          '"source":"配電盤","source_final":true,"translation":"distribution board",'
          '"translation_final":false,"terms":[{"source":"配電盤","target":"distribution board"}]}',
        ),
      )!;
      expect(parsed.source, '配電盤');
      expect(parsed.terms.single.target, 'distribution board');
      expect(Caption.parse(utf8.encode('{"v":2}')), isNull);
      expect(Caption.parse([0xff, 0x00]), isNull);
    });

    test('訳が出なかったことを読み取る', () {
      Caption read(Map<String, Object> extra) => Caption.fromJson({
        'id': 'a',
        'speaker': 'w',
        'source_language': 'ja',
        'language': 'en',
        'source': 'えーと',
        'translation': '',
        'terms': <Object>[],
        ...extra,
      });
      expect(read({'translation_final': false, 'missed': true}).missed, isTrue);
      expect(read({'translation_final': false}).missed, isFalse); // まだ待っている
      expect(read({}).missed, isTrue); // 保存された字幕に、訳がない
      expect(read({'translation': 'Well'}).missed, isFalse);
    });

    test('更新は同じ行に反映し、他人向けの訳は出さない', () {
      final log = CaptionLog(me: 'me', language: 'en', limit: 2);
      expect(log.add(caption(translation: 'He')), isTrue);
      expect(log.add(caption(id: 'c2', speaker: 'me', language: 'ja')), isTrue);
      expect(log.add(caption(id: 'c3', language: 'zh')), isFalse);
      log.add(caption(translation: 'Hello'));
      expect(log.items.map((c) => c.translation), ['Hello', 'Hello']);
      log.add(caption(id: 'c4'));
      expect(log.items.map((c) => c.id), ['c2', 'c4']);
    });

    test('通信が切れていた間の発言だと分かる。LiveKitが先に届けていても変わらない', () {
      final log = CaptionLog(me: 'me', language: 'en')..add(caption(id: 'seen'));
      log.onCutOff();
      log.add(caption(id: 'resent')); // LiveKitが送り直したもの
      for (final id in ['seen', 'resent', 'unseen']) {
        log.add(caption(id: id), late: true);
      }
      log.add(caption(id: 'new'));
      expect(log.items.where(log.isLate).map((c) => c.id), ['resent', 'unseen']);

      // もう一度切れても、前に届いたものを、その間の発言とは言わない
      log.onCutOff();
      log.add(caption(id: 'new'), late: true);
      expect(log.items.where(log.isLate).map((c) => c.id), ['resent', 'unseen']);
    });
  });

  group('小型ディスプレイ', () {
    const display = DisplayCapabilities(languages: {'ja', 'en'}, columns: 10, lines: 2);

    test('全角は2文字分として折り返す', () {
      expect(wrapText('配電盤の遮断器', 10), ['配電盤の遮', '断器']);
      expect(wrapText('Open the main valve', 10), ['Open the', 'main valve']);
      expect(wrapText('supercalifragilistic', 10), ['supercalif', 'ragilistic']);
      expect(wrapText('バルブV-12を閉める', 10), ['バルブV-12', 'を閉める']);
      expect(wrapText('  ', 10), isEmpty);
    });
    test('入りきらなければ新しい部分を残す', () {
      expect(compactLines(caption(translation: 'one two three four five six'), display), [
        'three four',
        'five six',
      ]);
    });
    test('文字が内蔵されていない言語は送らない', () {
      expect(compactLines(caption(language: 'zh'), display), isNull);
    });
  });

  test('イヤホンの見分け', () {
    expect(isHeadset(device('bluetooth', 'Pixel Buds')), isTrue);
    expect(isHeadset(device('wired-headset')), isTrue);
    expect(isHeadset(device('00:11:22', 'WH-1000XM5', 'BluetoothA2DPOutput')), isTrue);
    expect(isHeadset(device('Wired Headphones', 'Headphones', 'Headphones')), isTrue);
    expect(isHeadset(device('speaker', 'Speakerphone')), isFalse);
    expect(isHeadset(device('earpiece', 'Earpiece')), isFalse);
    expect(isHeadset(device('Built-In Speaker', 'Speaker', 'Speaker')), isFalse);
    expect(isHeadset(device('a1', 'ヘッドホン (WH-1000XM5)')), isTrue);
    expect(isHeadset(device('a1', '耳机 (Realtek(R) Audio)')), isTrue);
    expect(isHeadset(device('a1', 'スピーカー/ヘッドホン (Realtek(R) Audio)')), isFalse);

    // ブラウザでは、つながっていても使っていないイヤホンは数えない
    final headphones = device('a1', 'ヘッドホン (WH-1000XM5)');
    expect(playsOnHeadset([device('default', '既定 - スピーカー (USB)'), headphones]), isFalse);
    expect(playsOnHeadset([device('default', '既定 - ヘッドホン (WH-1000XM5)'), headphones]), isTrue);
    expect(playsOnHeadset([device('speaker', 'Speakerphone'), device('wired-headset')]), isTrue);
  });

  test('iPhoneが伝える再生先から、イヤホンを見分ける', () {
    // スピーカー以外で鳴っているときも、選択肢として Speaker が一緒に届く
    final speaker = device('Speaker', 'Speaker', 'Speaker');
    expect(playsOnHeadset([device('Speaker', 'スピーカー', 'Speaker')]), isFalse);
    expect(playsOnHeadset([speaker, device('Built-In Receiver', 'レシーバー', 'Receiver')]), isFalse);
    expect(playsOnHeadset([speaker, device('Wired Headphones', 'ヘッドフォン', 'Headphones')]), isTrue);
    expect(playsOnHeadset([speaker, device('00:11:22-tsco', '現場用', 'BluetoothHFP')]), isTrue);
    expect(playsOnHeadset([speaker, device('usb-1', 'EarPods', 'USBAudio')]), isTrue);
  });

  test('iPhoneでは、カメラとマイクの確認をOSに任せる', () async {
    // 部品に問い合わせると、この環境ではMissingPluginExceptionになる
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(await requestPhonePermissions(camera: true), isTrue);
  });

  group('API', () {
    ApiClient client(http.Response response) =>
        ApiClient(baseUrl: 'http://api.test', client: MockClient((_) async => response));
    Matcher fails(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

    test('サーバーのエラー名を伝える', () async {
      await expectLater(
        client(http.Response('{"detail":"broadcast_busy"}', 409)).join('b', 'ja'),
        fails('broadcast_busy'),
      );
      await expectLater(client(http.Response('<html>', 502)).broadcasts(), fails('http_502'));
      await expectLater(client(http.Response('<html>', 200)).broadcasts(), fails('invalid_url'));
      await expectLater(ApiClient(baseUrl: 'てすと').broadcasts(), fails('invalid_url'));
    });
    test('本文のない応答を受け付ける', () => client(http.Response('', 204)).end('b'));
  });
}
