import 'dart:convert';

/// 用語集に登録されている用語と、その訳。
class Term {
  const Term(this.source, this.target);

  final String source;
  final String target;
}

/// 字幕1件。翻訳エージェントは、変わるたびに全文を送ってくる。
class Caption {
  const Caption({
    required this.id,
    required this.speaker,
    required this.sourceLanguage,
    required this.language,
    required this.source,
    required this.translation,
    required this.translationFinal,
    this.missed = false,
    this.terms = const [],
  });

  /// 解釈できない内容ならnullを返す。
  static Caption? parse(List<int> data) {
    try {
      final json = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
      return json['v'] == 1 ? Caption.fromJson(json) : null;
    } on Object {
      return null;
    }
  }

  factory Caption.fromJson(Map<String, dynamic> json) => Caption(
    id: json['id'] as String,
    speaker: json['speaker'] as String,
    sourceLanguage: json['source_language'] as String,
    language: json['language'] as String,
    source: json['source'] as String,
    translation: json['translation'] as String,
    translationFinal: json['translation_final'] as bool? ?? true, // 保存された字幕は確定している
    missed:
        json['missed'] as bool? ??
        (!json.containsKey('translation_final') && json['translation'] == ''),
    terms: [
      for (final t in (json['terms'] as List<dynamic>).cast<Map<String, dynamic>>())
        Term(t['source'] as String, t['target'] as String),
    ],
  );

  final String id;
  final String speaker;
  final String sourceLanguage;
  final String language;
  final String source;
  final String translation;
  final bool translationFinal;

  /// 待っても訳が出なかった。
  final bool missed;
  final List<Term> terms;
}

/// 自分に関係する字幕だけを、話された順に持つ。
class CaptionLog {
  CaptionLog({required this.me, required this.language, this.limit = 200});

  final String me;
  final String language;
  final int limit;
  final Map<String, Caption> _items = {};

  /// 通信が切れていた間に話され、後から届いたもの。
  final Set<String> _late = {};

  /// 通信が切れる前に、もう出ていたもの。
  Set<String> _beforeCut = const {};

  List<Caption> get items => List.unmodifiable(_items.values);

  bool isLate(Caption caption) => _late.contains(caption.id);

  /// 通信が切れたとき。
  void onCutOff() => _beforeCut = _items.keys.toSet();

  /// 字幕を取り込む。表示に関係しないものなら、falseを返す。
  ///
  /// [late] は、通信が切れていた人に送り直されたもの。切れる前に見たものも混じっている。
  /// LiveKitも、切れていた間の知らせを送り直すので、ふつうの字幕として先に届いていることがある。
  bool add(Caption caption, {bool late = false}) {
    // 相手の発言は、自分の言語への訳だけを出す。自分の発言は、相手に届いた訳を出す
    if (caption.speaker != me && caption.language != language) return false;
    if (late && !_beforeCut.contains(caption.id)) _late.add(caption.id);
    _items[caption.id] = caption;
    if (_items.length > limit) _late.remove(_items.remove(_items.keys.first)!.id);
    return true;
  }
}
