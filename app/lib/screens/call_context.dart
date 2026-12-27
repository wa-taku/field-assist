import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../l10n/strings.dart';

/// 配信を始める前に、作業の場面と内容を伝える。翻訳は、これに合わせて言葉を選ぶ。
class CallContextTile extends StatelessWidget {
  const CallContextTile({
    super.key,
    required this.scenes,
    required this.value,
    required this.onChanged,
  });

  final List<Scene> scenes;
  final CallContext value;
  final ValueChanged<CallContext> onChanged;

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), locale = Localizations.localeOf(context).languageCode;
    final scene = scenes.where((s) => s.id == value.scene).firstOrNull;
    final summary = [?scene?.name(locale), if (value.topic.isNotEmpty) value.topic].join(' / ');
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: const Icon(Icons.work_outline),
        title: Text(strings.contextTitle),
        subtitle: Text(
          summary.isEmpty ? strings.contextHint : summary,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () async {
          final picked = await showModalBottomSheet<CallContext>(
            context: context,
            isScrollControlled: true, // キーボードを出しても、入力欄が隠れないようにする
            useSafeArea: true,
            showDragHandle: true,
            builder: (_) => _ContextSheet(scenes: scenes, initial: value),
          );
          if (picked != null) onChanged(picked);
        },
      ),
    );
  }
}

class _ContextSheet extends StatefulWidget {
  const _ContextSheet({required this.scenes, required this.initial});

  final List<Scene> scenes;
  final CallContext initial;

  @override
  State<_ContextSheet> createState() => _ContextSheetState();
}

class _ContextSheetState extends State<_ContextSheet> {
  late String? _scene = widget.initial.scene;
  late final _topic = TextEditingController(text: widget.initial.topic);

  @override
  void dispose() {
    _topic.dispose();
    super.dispose();
  }

  void _done() => Navigator.pop(context, CallContext(scene: _scene, topic: _topic.text.trim()));

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), locale = Localizations.localeOf(context).languageCode;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 16,
        children: [
          Text(strings.contextTitle, style: Theme.of(context).textTheme.titleLarge),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              ChoiceChip(
                label: Text(strings.sceneNone),
                selected: _scene == null,
                onSelected: (_) => setState(() => _scene = null),
              ),
              for (final scene in widget.scenes)
                ChoiceChip(
                  label: Text(scene.name(locale)),
                  selected: _scene == scene.id,
                  onSelected: (_) => setState(() => _scene = scene.id),
                ),
            ],
          ),
          TextField(
            controller: _topic,
            maxLength: 200,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _done(),
            decoration: InputDecoration(
              labelText: strings.topicLabel,
              hintText: strings.topicExample,
              helperText: strings.topicNote,
              helperMaxLines: 4,
              border: const OutlineInputBorder(),
            ),
          ),
          FilledButton(onPressed: _done, child: Text(strings.contextDone)),
        ],
      ),
    );
  }
}
