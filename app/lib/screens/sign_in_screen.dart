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
  late ServerPlace _place = widget.settings.server;
  late final _url = TextEditingController(text: widget.settings.apiUrl);
  ServerInfo? _server;
  ApiException? _error;
  bool _busy = false;
  bool _editServer = false;

  @override
  void initState() {
    super.initState();
    if (!widget.settings.choosingServer && _url.text.isNotEmpty) _connect();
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

  /// 応答を待っている間でも、別の接続先に切り替えられる。
  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _server = null;
      _error = null;
    });
    ServerInfo? server;
    ApiException? error;
    try {
      server = await widget.settings.connect(_place, _url.text);
      if (server == null) return; // 別の接続先を選んだ。画面は、そちらの結果で変わる
    } on ApiException catch (e) {
      error = e;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _server = server;
      _error = error;
      _editServer = false;
    });
  }

  void _choose(ServerPlace place) {
    _place = place;
    _url.text = widget.settings.urlOf(place);
    if (_url.text.isEmpty) {
      widget.settings.cancelConnecting();
      setState(() {
        _busy = false;
        _server = null;
        _error = null;
      });
    } else {
      _connect();
    }
  }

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
                      SegmentedButton<ServerPlace>(
                        segments: [
                          ButtonSegment(
                            value: ServerPlace.cloud,
                            label: Text(strings.serverCloud),
                            icon: const Icon(Icons.cloud_outlined),
                          ),
                          ButtonSegment(
                            value: ServerPlace.local,
                            label: Text(strings.serverLocal),
                            icon: const Icon(Icons.computer_outlined),
                          ),
                        ],
                        selected: {_place},
                        onSelectionChanged: (selected) => _choose(selected.single),
                      ),
                      TextFormField(
                        controller: _url,
                        decoration: InputDecoration(
                          labelText: strings.serverUrl,
                          helperText: switch (_place) {
                            ServerPlace.cloud => strings.serverCloudHint,
                            ServerPlace.local => strings.serverLocalHint,
                          },
                          helperMaxLines: 3,
                        ),
                        keyboardType: TextInputType.url,
                        textDirection: TextDirection.ltr,
                        autocorrect: false,
                        onFieldSubmitted: (_) => _connect(),
                      ),
                      OutlinedButton(
                        onPressed: _busy && server == null ? null : _connect,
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
