/// Connection settings for the Supabase project that holds accounts, the
/// blog, chat, following, notifications and progress sync.
///
/// Both values are public (they identify the project); access is controlled by
/// the database's row-level security (supabase/migrations).
///
/// Fill in [_projectUrl] and [_publishableKey] from Supabase dashboard >
/// Project Settings > API (see docs/supabase-setup.md), or pass them when
/// building:
///   --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...
class SupabaseConfig {
  static const String _projectUrl = '';
  static const String _publishableKey = '';

  static const String url =
      String.fromEnvironment('SUPABASE_URL', defaultValue: _projectUrl);
  static const String anonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: _publishableKey);

  static bool get isConfigured => url.isNotEmpty && anonKey.isNotEmpty;

  /// Where sign-up confirmation and password-reset emails send the user back
  /// to. Must be listed in Supabase > Authentication > URL Configuration.
  static const String authRedirectUrl = 'com.faithmission.app://login-callback';
}
