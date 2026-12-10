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
  // The "imba" project; Faith Mission uses only its own `bible` schema.
  static const String _projectUrl = 'https://asbrzbqgakrkwefycpyw.supabase.co';
  static const String _publishableKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImFzYnJ6YnFnYWtya3dlZnljcHl3Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTYwNjI2MzYsImV4cCI6MjExMTYzODYzNn0.hdUlPEeRCpOVenG6QsSFN8EBH38EYe5ThFaJk4AscEQ';

  static const String url =
      String.fromEnvironment('SUPABASE_URL', defaultValue: _projectUrl);
  static const String anonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: _publishableKey);

  static bool get isConfigured => url.isNotEmpty && anonKey.isNotEmpty;

  /// Faith Mission's tables live in their own schema, so the app can share a
  /// Supabase project with another app. Must be listed under Project Settings
  /// > Data API > Exposed schemas.
  static const String schema = 'bible';

  /// Marks sign-in accounts created by Faith Mission (in the user metadata),
  /// so deleting a Faith Mission account never deletes another app's account.
  static const String appTag = 'faith_mission';

  /// Where sign-up confirmation and password-reset emails send the user back
  /// to. Must be listed in Supabase > Authentication > URL Configuration.
  static const String authRedirectUrl = 'com.faithmission.app://login-callback';
}
