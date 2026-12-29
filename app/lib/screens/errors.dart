import '../core/api_client.dart';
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
