/// Connection details for the app's Supabase project.
///
/// They are baked into the app at build time:
///
///   flutter build apk --release \
///     --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co \
///     --dart-define=SUPABASE_ANON_KEY=YOUR-ANON-OR-PUBLISHABLE-KEY
///
/// The anon (publishable) key is meant to ship inside apps; the database's
/// row-level security rules (supabase/setup.sql) protect the data. Never put
/// the service_role (secret) key in the app.
library;

import 'dart:convert';

class SupabaseConfig {
  SupabaseConfig._();

  static const String url = String.fromEnvironment('SUPABASE_URL');
  static const String anonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

  static bool get isConfigured =>
      url.isNotEmpty && anonKey.isNotEmpty && !usesSecretKey;

  /// True if the build was given a secret key by mistake. Such a key
  /// bypasses every security rule, so the app refuses to use it.
  static bool get usesSecretKey {
    if (anonKey.startsWith('sb_secret_')) return true;
    final parts = anonKey.split('.');
    if (parts.length != 3) return false;
    try {
      final payload = utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
      return (jsonDecode(payload) as Map)['role'] == 'service_role';
    } catch (_) {
      return false;
    }
  }

  /// Where sign-up confirmation and password-reset emails send the user
  /// back to. Add this exact value under Authentication -> URL
  /// Configuration -> Redirect URLs in the Supabase dashboard.
  static const String authRedirectUrl = 'com.faithmission.app://login-callback';
}
