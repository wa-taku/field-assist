import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/settings.dart';
import '../l10n/strings.dart';
import 'errors.dart';
import 'fit_text.dart';

/// 初めてサインインした人が、招待コードで会社に参加する。
class JoinOrganizationScreen extends StatefulWidget {
  const JoinOrganizationScreen({super.key, required this.settings});

  final Settings settings;

  @override
  State<JoinOrganizationScreen> createState() => _JoinOrganizationScreenState();
}

class _JoinOrganizationScreenState extends State<JoinOrganizationScreen> {
  final _form = GlobalKey<FormState>();
  final _invite = TextEditingController();
  late final _name = TextEditingController(text: widget.settings.name);
  ApiException? _error;
  bool _busy = false;

  @override
  void dispose() {
    _invite.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.settings.joinOrganization(invite: _invite.text.trim(), name: _name.text.trim());
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context), error = _error;
    String? required(String? value) =>
        value == null || value.trim().isEmpty ? strings.required : null;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 16,
                  children: [
                    Text(strings.joinTitle, style: theme.textTheme.headlineMedium),
                    Text(strings.joinBody),
                    TextFormField(
                      controller: _name,
                      maxLength: 40,
                      decoration: InputDecoration(labelText: strings.yourName, counterText: ''),
                      textInputAction: TextInputAction.next,
                      validator: required,
                    ),
                    TextFormField(
                      controller: _invite,
                      decoration: InputDecoration(labelText: strings.inviteCode),
                      textCapitalization: TextCapitalization.characters,
                      autocorrect: false,
                      onFieldSubmitted: (_) => _submit(),
                      validator: required,
                    ),
                    if (error != null)
                      Text(
                        errorMessage(strings, error),
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    FilledButton(onPressed: _busy ? null : _submit, child: FitText(strings.join)),
                    TextButton(onPressed: widget.settings.signOut, child: Text(strings.signOut)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
