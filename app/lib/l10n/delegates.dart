import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import 'strings.dart';

/// アプリの文言と、Flutterの部品の文言（コピー、戻るなど）。
/// Flutterにない言語の部品は、その言語を話す人に近い言語で補う。
final List<LocalizationsDelegate<dynamic>> localizationsDelegates = [
  Strings.delegate,
  for (final delegate in Strings.localizationsDelegates.skip(1)) _Nearest(delegate),
];

const _nearest = {'sd': 'ur', 'jv': 'id', 'su': 'id'};

class _Nearest<T> extends LocalizationsDelegate<T> {
  const _Nearest(this._original);

  final LocalizationsDelegate<T> _original;

  @override
  Type get type => _original.type;

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<T> load(Locale locale) => _original.load(
    _original.isSupported(locale) ? locale : Locale(_nearest[locale.languageCode] ?? 'en'),
  );

  @override
  bool shouldReload(_Nearest<T> old) => false;
}

/// 日付の書き方。
DateFormat dateFormat(BuildContext context) {
  final locale = Localizations.localeOf(context);
  final name = locale.toString();
  return DateFormat.yMMMd(
    DateFormat.localeExists(name) || DateFormat.localeExists(locale.languageCode)
        ? name
        : _nearest[locale.languageCode] ?? 'en',
  );
}
