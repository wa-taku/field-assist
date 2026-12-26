import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/settings.dart';
import '../l10n/strings.dart';
import 'errors.dart';
import 'language_picker.dart';

/// サーバーの設定に合わせて、Entra External ID か開発用のアクセスコードでサインインする。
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
  ServerInfo? _server;
  ApiException? _error;
  bool _busy = false;
  bool _editServer = false;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect() => _run(() async {
    setState(() => _server = null);
    final server = await widget.settings.connect(_url.text);
    if (!mounted) return;
    setState(() {
      _server = server;
      _editServer = false;
    });
  });

  Future<void> _signIn(ServerInfo server) async {
    if (server.entra case final login?) {
      return _run(() => widget.settings.signInWithEntra(login));
    }
    if (!_form.currentState!.validate()) return;
    await _run(
      () => widget.settings.signInWithCode(accessCode: _code.text.trim(), name: _name.text.trim()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings.of(context), theme = Theme.of(context);
    final server = _server, error = _error;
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
                    if (server != null)
                      Text(server.entra == null ? strings.signInBody : strings.signInEntraBody),
                    LanguagePicker(settings: widget.settings),
                    if (server != null && server.entra == null) ...[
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
                        onFieldSubmitted: (_) => _signIn(server),
                        validator: required,
                      ),
                    ],
                    if (_busy && server == null) const Center(child: CircularProgressIndicator()),
                    if (error != null)
                      Text(
                        errorMessage(strings, error),
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    if (server != null)
                      FilledButton(
                        onPressed: _busy ? null : () => _signIn(server),
                        child: Text(strings.signIn),
                      ),
                    if (server == null || _editServer) ...[
                      TextFormField(
                        controller: _url,
                        decoration: InputDecoration(labelText: strings.serverUrl),
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        onFieldSubmitted: (_) => _connect(),
                      ),
                      OutlinedButton(
                        onPressed: _busy ? null : _connect,
                        child: Text(strings.connect),
                      ),
                    ] else
                      TextButton(
                        onPressed: () => setState(() => _editServer = true),
                        child: Text(strings.changeServer),
                      ),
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
