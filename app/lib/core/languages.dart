import 'dart:ui';

/// 言語の呼び名。[own] は、その言語自身での呼び名。
class Language {
  const Language(
    this.own, {
    required this.en,
    required this.ja,
    required this.zh,
    this.rtl = false,
  });

  final String own;
  final String en;
  final String ja;
  final String zh;

  /// 右から左に書くか。
  final bool rtl;

  /// 画面の言語での呼び名。
  String name(String screenLanguage) => switch (screenLanguage) {
    'ja' => ja,
    'zh' => zh,
    _ => en,
  };

  /// どの呼び名で探しても見つかるようにする。変換する前のひらがなでもよい。
  bool matches(String query) {
    final wanted = _fold(query.trim());
    return [own, en, ja, zh].any((name) => _fold(name).contains(wanted));
  }

  static String _fold(String text) => String.fromCharCodes([
    for (final c in text.toLowerCase().runes) c >= 0x3041 && c <= 0x3096 ? c + 0x60 : c,
  ]);
}

/// 話す言語として選べるもの。Gemini 4 Live Translateの公式の一覧に合わせる。
/// サーバーの一覧（server/agent/languages.py）と同じにする。
const languages = {
  'af': Language('Afrikaans', en: 'Afrikaans', ja: 'アフリカーンス語', zh: '南非荷兰语'),
  'ak': Language('Akan', en: 'Akan', ja: 'アカン語', zh: '阿肯语'),
  'am': Language('አማርኛ', en: 'Amharic', ja: 'アムハラ語', zh: '阿姆哈拉语'),
  'ar': Language('العربية', en: 'Arabic', ja: 'アラビア語', zh: '阿拉伯语', rtl: true),
  'az': Language('Azərbaycan', en: 'Azerbaijani', ja: 'アゼルバイジャン語', zh: '阿塞拜疆语'),
  'be': Language('Беларуская', en: 'Belarusian', ja: 'ベラルーシ語', zh: '白俄罗斯语'),
  'bg': Language('Български', en: 'Bulgarian', ja: 'ブルガリア語', zh: '保加利亚语'),
  'bn': Language('বাংলা', en: 'Bengali', ja: 'ベンガル語', zh: '孟加拉语'),
  'ca': Language('Català', en: 'Catalan', ja: 'カタロニア語', zh: '加泰罗尼亚语'),
  'cs': Language('Čeština', en: 'Czech', ja: 'チェコ語', zh: '捷克语'),
  'da': Language('Dansk', en: 'Danish', ja: 'デンマーク語', zh: '丹麦语'),
  'de': Language('Deutsch', en: 'German', ja: 'ドイツ語', zh: '德语'),
  'el': Language('Ελληνικά', en: 'Greek', ja: 'ギリシャ語', zh: '希腊语'),
  'en': Language('English', en: 'English', ja: '英語', zh: '英语'),
  'es': Language('Español', en: 'Spanish', ja: 'スペイン語', zh: '西班牙语'),
  'et': Language('Eesti', en: 'Estonian', ja: 'エストニア語', zh: '爱沙尼亚语'),
  'eu': Language('Euskara', en: 'Basque', ja: 'バスク語', zh: '巴斯克语'),
  'fa': Language('فارسی', en: 'Persian', ja: 'ペルシア語', zh: '波斯语', rtl: true),
  'fi': Language('Suomi', en: 'Finnish', ja: 'フィンランド語', zh: '芬兰语'),
  'fil': Language('Filipino', en: 'Filipino (Tagalog)', ja: 'フィリピン語（タガログ語）', zh: '菲律宾语（他加禄语）'),
  'fr': Language('Français', en: 'French', ja: 'フランス語', zh: '法语'),
  'gl': Language('Galego', en: 'Galician', ja: 'ガリシア語', zh: '加利西亚语'),
  'gu': Language('ગુજરાતી', en: 'Gujarati', ja: 'グジャラート語', zh: '古吉拉特语'),
  'ha': Language('Hausa', en: 'Hausa', ja: 'ハウサ語', zh: '豪萨语'),
  'he': Language('עברית', en: 'Hebrew', ja: 'ヘブライ語', zh: '希伯来语', rtl: true),
  'hi': Language('हिन्दी', en: 'Hindi', ja: 'ヒンディー語', zh: '印地语'),
  'hr': Language('Hrvatski', en: 'Croatian', ja: 'クロアチア語', zh: '克罗地亚语'),
  'hu': Language('Magyar', en: 'Hungarian', ja: 'ハンガリー語', zh: '匈牙利语'),
  'hy': Language('Հայերեն', en: 'Armenian', ja: 'アルメニア語', zh: '亚美尼亚语'),
  'id': Language('Bahasa Indonesia', en: 'Indonesian', ja: 'インドネシア語', zh: '印度尼西亚语'),
  'is': Language('Íslenska', en: 'Icelandic', ja: 'アイスランド語', zh: '冰岛语'),
  'it': Language('Italiano', en: 'Italian', ja: 'イタリア語', zh: '意大利语'),
  'ja': Language('日本語', en: 'Japanese', ja: '日本語', zh: '日语'),
  'jv': Language('Basa Jawa', en: 'Javanese', ja: 'ジャワ語', zh: '爪哇语'),
  'ka': Language('ქართული', en: 'Georgian', ja: 'ジョージア語', zh: '格鲁吉亚语'),
  'kk': Language('Қазақ тілі', en: 'Kazakh', ja: 'カザフ語', zh: '哈萨克语'),
  'km': Language('ខ្មែរ', en: 'Khmer (Cambodian)', ja: 'クメール語（カンボジア）', zh: '高棉语（柬埔寨）'),
  'kn': Language('ಕನ್ನಡ', en: 'Kannada', ja: 'カンナダ語', zh: '卡纳达语'),
  'ko': Language('한국어', en: 'Korean', ja: '韓国語', zh: '韩语'),
  'lo': Language('ລາວ', en: 'Lao', ja: 'ラオス語（ラオ語）', zh: '老挝语'),
  'lt': Language('Lietuvių', en: 'Lithuanian', ja: 'リトアニア語', zh: '立陶宛语'),
  'lv': Language('Latviešu', en: 'Latvian', ja: 'ラトビア語', zh: '拉脱维亚语'),
  'mk': Language('Македонски', en: 'Macedonian', ja: 'マケドニア語', zh: '马其顿语'),
  'ml': Language('മലയാളം', en: 'Malayalam', ja: 'マラヤーラム語', zh: '马拉雅拉姆语'),
  'mn': Language('Монгол', en: 'Mongolian', ja: 'モンゴル語', zh: '蒙古语'),
  'mr': Language('मराठी', en: 'Marathi', ja: 'マラーティー語', zh: '马拉地语'),
  'ms': Language('Bahasa Melayu', en: 'Malay', ja: 'マレー語', zh: '马来语'),
  'my': Language('မြန်မာ', en: 'Burmese (Myanmar)', ja: 'ミャンマー語（ビルマ語）', zh: '缅甸语'),
  'ne': Language('नेपाली', en: 'Nepali', ja: 'ネパール語', zh: '尼泊尔语'),
  'nl': Language('Nederlands', en: 'Dutch', ja: 'オランダ語', zh: '荷兰语'),
  'no': Language('Norsk', en: 'Norwegian', ja: 'ノルウェー語', zh: '挪威语'),
  'pa': Language('ਪੰਜਾਬੀ', en: 'Punjabi', ja: 'パンジャブ語', zh: '旁遮普语'),
  'pl': Language('Polski', en: 'Polish', ja: 'ポーランド語', zh: '波兰语'),
  'pt-BR': Language(
    'Português (Brasil)',
    en: 'Portuguese (Brazil)',
    ja: 'ポルトガル語（ブラジル）',
    zh: '葡萄牙语（巴西）',
  ),
  'pt-PT': Language(
    'Português (Portugal)',
    en: 'Portuguese (Portugal)',
    ja: 'ポルトガル語（ポルトガル）',
    zh: '葡萄牙语（葡萄牙）',
  ),
  'ro': Language('Română', en: 'Romanian', ja: 'ルーマニア語', zh: '罗马尼亚语'),
  'ru': Language('Русский', en: 'Russian', ja: 'ロシア語', zh: '俄语'),
  'rw': Language('Ikinyarwanda', en: 'Kinyarwanda', ja: 'キニアルワンダ語', zh: '卢旺达语'),
  'sd': Language('سنڌي', en: 'Sindhi', ja: 'シンド語', zh: '信德语', rtl: true),
  'si': Language('සිංහල', en: 'Sinhala', ja: 'シンハラ語', zh: '僧伽罗语'),
  'sk': Language('Slovenčina', en: 'Slovak', ja: 'スロバキア語', zh: '斯洛伐克语'),
  'sl': Language('Slovenščina', en: 'Slovenian', ja: 'スロベニア語', zh: '斯洛文尼亚语'),
  'sq': Language('Shqip', en: 'Albanian', ja: 'アルバニア語', zh: '阿尔巴尼亚语'),
  'sr': Language('Српски', en: 'Serbian', ja: 'セルビア語', zh: '塞尔维亚语'),
  'su': Language('Basa Sunda', en: 'Sundanese', ja: 'スンダ語', zh: '巽他语'),
  'sv': Language('Svenska', en: 'Swedish', ja: 'スウェーデン語', zh: '瑞典语'),
  'sw': Language('Kiswahili', en: 'Swahili', ja: 'スワヒリ語', zh: '斯瓦希里语'),
  'ta': Language('தமிழ்', en: 'Tamil', ja: 'タミル語', zh: '泰米尔语'),
  'te': Language('తెలుగు', en: 'Telugu', ja: 'テルグ語', zh: '泰卢固语'),
  'th': Language('ไทย', en: 'Thai', ja: 'タイ語', zh: '泰语'),
  'tr': Language('Türkçe', en: 'Turkish', ja: 'トルコ語', zh: '土耳其语'),
  'uk': Language('Українська', en: 'Ukrainian', ja: 'ウクライナ語', zh: '乌克兰语'),
  'ur': Language('اردو', en: 'Urdu', ja: 'ウルドゥー語', zh: '乌尔都语', rtl: true),
  'uz': Language('O‘zbek', en: 'Uzbek', ja: 'ウズベク語', zh: '乌兹别克语'),
  'vi': Language('Tiếng Việt', en: 'Vietnamese', ja: 'ベトナム語', zh: '越南语'),
  'zh': Language('中文（简体）', en: 'Chinese (Simplified)', ja: '中国語（簡体字）', zh: '中文（简体）'),
  'zh-Hant': Language('中文（繁體）', en: 'Chinese (Traditional)', ja: '中国語（繁体字）', zh: '中文（繁体）'),
  'zu': Language('isiZulu', en: 'Zulu', ja: 'ズールー語', zh: '祖鲁语'),
};

/// 文を書く向き。
TextDirection textDirection(String language) =>
    languages[language]?.rtl ?? false ? TextDirection.rtl : TextDirection.ltr;

/// 字幕の言語の呼び名。知らない言語なら、記号のまま返す。
String languageName(String? code) => languages[code]?.own ?? code ?? '';

String _base(String code) => code.split('-').first;

/// 話し言葉としては同じ言語か。「pt-BR」と「pt-PT」、簡体字と繁体字は、訳さずに通じる。
bool sameSpeech(String? a, String? b) => a != null && b != null && _base(a) == _base(b);

/// 端末の言語に合う、話す言語。なければ英語。
String languageFor(Locale device) {
  final code = switch (device.languageCode) {
    'zh' =>
      device.scriptCode == 'Hant' || const {'TW', 'HK', 'MO'}.contains(device.countryCode)
          ? 'zh-Hant'
          : 'zh',
    'pt' => device.countryCode == 'PT' ? 'pt-PT' : 'pt-BR',
    'nb' || 'nn' => 'no',
    'tl' => 'fil',
    'iw' => 'he',
    'in' => 'id',
    final other => other,
  };
  return languages.containsKey(code) ? code : 'en';
}

/// 画面の言語。文言は日本語・英語・中国語だけなので、ほかの言語を話す人には、端末の言語か英語で出す。
Locale screenLocale(String language, Locale device) {
  const written = {'ja', 'en', 'zh'};
  return Locale(
    [_base(language), device.languageCode].firstWhere(written.contains, orElse: () => 'en'),
  );
}

/// 言語によって字形が違う文字があるため、文の言語に合った字形で表示する。
Locale textLocale(String language) => switch (language.split('-')) {
  ['zh'] => const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
  ['zh', final script] => Locale.fromSubtags(languageCode: 'zh', scriptCode: script),
  [final code, final country] => Locale(code, country),
  _ => Locale(language),
};
