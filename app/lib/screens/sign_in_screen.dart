import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/settings.dart';
import '../l10n/strings.dart';
import 'errors.dart';
import 'language_picker.dart';

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key, required this.settings});

  final Settings settings;

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _form = GlobalKey<FormState>();
  final _code = TextEditingController();
  late final _name = TextEditingController(text: widget.settings.name);
  late final _url = TextEditingController(text: widget.settings.apiUrl);
  ApiException? _error;
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.settings.signIn(
        apiUrl: _url.text,
        accessCode: _code.text.trim(),
        name: _name.text.trim(),
      );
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
                    Text(strings.appTitle, style: theme.textTheme.headlineMedium),
                    Text(strings.signInBody),
                    LanguagePicker(settings: widget.settings),
                    TextFormField(
                      controller: _name,
                      maxLength: 40,
                      decoration: InputDecoration(labelText: strings.yourName, counterText: ''),
                      textInputAction: TextInputAction.next,
                      validator: required,
                    ),
                    TextFormField(
                      controller: _code,
                      decoration: InputDecoration(labelText: strings.accessCode),
                      obscureText: true,
                      autocorrect: false,
                      onFieldSubmitted: (_) => _submit(),
                      validator: required,
                    ),
                    TextFormField(
                      controller: _url,
                      decoration: InputDecoration(labelText: strings.serverUrl),
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      validator: required,
                    ),
                    if (error != null)
                      Text(
                        errorMessage(strings, error),
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    FilledButton(onPressed: _busy ? null : _submit, child: Text(strings.signIn)),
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
