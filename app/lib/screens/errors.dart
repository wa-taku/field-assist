import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/api_client.dart';
import '../core/settings.dart';
import '../l10n/strings.dart';

String errorMessage(Strings strings, ApiException error) => switch (error.code) {
  'invalid_access_code' => strings.errorAccessCode,
  'too_many_attempts' => strings.errorTooManyAttempts,
  'offline' => strings.errorOffline,
  'invalid_url' || 'http_404' => strings.errorUrl,
  'https_required' => strings.errorHttps,
  'sign_in_required' => strings.endedSignIn,
  'sign_in_failed' => strings.errorSignIn,
  'web_sign_in_unsupported' => strings.errorWebSignIn,
  'invalid_invite' => strings.errorInvite,
  'organization_required' => strings.errorOrganization,
  'history_not_found' => strings.historyGone,
  _ => strings.errorOther,
};

/// 開いている画面を閉じて、サインインの画面に進む。
void signInAgain(BuildContext context, Settings settings) {
  Navigator.of(context).popUntil((route) => route.isFirst);
  unawaited(settings.signOut());
}

/// うまくいかなかったことの知らせ。サインインの期限が切れていれば、やり直すボタンも出す。
class ErrorBanner extends StatelessWidget {
  const ErrorBanner({super.key, required this.settings, required this.error});

  final Settings settings;
  final ApiException error;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings.link,
    // 圏外なら、画面の上の帯が知らせている
    builder: (context, _) => error.code == 'offline' && settings.link.offline
        ? const SizedBox.shrink()
        : _banner(context),
  );

  Widget _banner(BuildContext context) {
    final strings = Strings.of(context), colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: colors.errorContainer,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text(errorMessage(strings, error), style: TextStyle(color: colors.onErrorContainer)),
          if (error.code == 'sign_in_required')
            FilledButton(
              onPressed: () => signInAgain(context, settings),
              child: Text(strings.signIn),
            ),
        ],
      ),
    );
  }
}
