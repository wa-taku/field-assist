import 'package:material_ui/material_ui.dart';

import '../core/languages.dart';
import '../core/settings.dart';
import '../l10n/strings.dart';

/// 自分が話す言語。押すと、選ぶ画面を開く。
class LanguagePicker extends StatelessWidget {
  const LanguagePicker({super.key, required this.settings});

  final Settings settings;

  Future<void> _choose(BuildContext context) async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => LanguageList(
        recent: settings.recentLanguages,
        all: settings.selectableLanguages,
        selected: settings.language,
      ),
    );
    if (chosen != null) await settings.setLanguage(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final language = settings.language, theme = Theme.of(context);
    return Semantics(
      button: true,
      child: InkWell(
        onTap: () => _choose(context),
        borderRadius: BorderRadius.circular(12),
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: Strings.of(context).myLanguage,
            suffixIcon: const Icon(Icons.expand_more),
          ),
          child: Text(
            languageName(language),
            style: theme.textTheme.titleMedium?.copyWith(locale: textLocale(language)),
          ),
        ),
      ),
    );
  }
}

/// 言語の一覧。言語名はその言語自身の表記で出し、画面の言語での呼び名を添える。
class LanguageList extends StatefulWidget {
  const LanguageList({super.key, required this.recent, required this.all, required this.selected});

  final List<String> recent;
  final Iterable<String> all;
  final String selected;

  @override
  State<LanguageList> createState() => _LanguageListState();
}

class _LanguageListState extends State<LanguageList> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context);
    final screen = Localizations.localeOf(context).languageCode;
    String name(String code) => languages[code]!.name(screen);

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
      child: Text(
        text,
        style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary),
      ),
    );
    Widget tile(String code) {
      final own = languages[code]!.own;
      return ListTile(
        minTileHeight: 56,
        contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        selected: code == widget.selected,
        title: Text(own, style: TextStyle(fontSize: 18, locale: textLocale(code))),
        subtitle: own == name(code) ? null : Text(name(code)),
        trailing: code == widget.selected ? const Icon(Icons.check) : null,
        onTap: () => Navigator.pop(context, code),
      );
    }

    final searching = _query.trim().isNotEmpty;
    final found = [
      for (final code in widget.all)
        if (!searching || languages[code]!.matches(_query)) code,
    ]..sort((a, b) => name(a).compareTo(name(b)));
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: TextField(
                autocorrect: false,
                textInputAction: TextInputAction.search,
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                  labelText: strings.searchLanguage,
                  prefixIcon: const Icon(Icons.search),
                ),
              ),
            ),
          ),
          if (!searching)
            SliverList.list(
              children: [
                heading(strings.recentLanguages),
                for (final code in widget.recent) tile(code),
                heading(strings.allLanguages),
              ],
            ),
          if (found.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Text(strings.noLanguageFound),
              ),
            ),
          SliverList.builder(itemCount: found.length, itemBuilder: (_, i) => tile(found[i])),
        ],
      ),
    );
  }
}
