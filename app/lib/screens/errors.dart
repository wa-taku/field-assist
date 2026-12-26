import '../core/api_client.dart';
import '../l10n/strings.dart';

String errorMessage(Strings strings, ApiException error) => switch (error.code) {
  'invalid_access_code' => strings.errorAccessCode,
  'offline' => strings.errorOffline,
  'invalid_url' || 'http_404' => strings.errorUrl,
  'sign_in_required' => strings.endedSignIn,
  _ => strings.errorOther,
};
