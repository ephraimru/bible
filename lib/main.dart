import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'config/supabase_config.dart';
import 'services/auth_service.dart';
import 'services/local_storage_service.dart';

/// Connects to Supabase. Without a configured project (see
/// docs/supabase-setup.md) it still starts, using a placeholder address, so
/// the Bible works offline and sign-in explains what's missing.
Future<void> _initSupabase() async {
  if (!SupabaseConfig.isConfigured) {
    debugPrint('Supabase is not configured: see docs/supabase-setup.md. '
        'Accounts, blog, chat and notifications will not work until it is.');
  }
  await Supabase.initialize(
    url: SupabaseConfig.isConfigured ? SupabaseConfig.url : 'https://not-configured.invalid',
    anonKey: SupabaseConfig.isConfigured ? SupabaseConfig.anonKey : 'not-configured',
    postgrestOptions: const PostgrestClientOptions(schema: SupabaseConfig.schema),
  );
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  
  // Local storage (Hive) for offline data: reading progress, settings, ...
  final localStorageService = LocalStorageService();
  await localStorageService.initialize();
  
  await _initSupabase();
  final authService = AuthService(
    client: Supabase.instance.client,
    localStorageService: localStorageService,
  );
  
  // Set preferred orientations (no-op on web/desktop)
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  
  // Set system UI overlay style
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.white,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );
  
  runApp(
    ProviderScope(
      overrides: [
        localStorageServiceProvider.overrideWithValue(localStorageService),
        authServiceProvider.overrideWithValue(authService),
      ],
      child: const FaithMissionApp(),
    ),
  );
}

class FaithMissionApp extends StatelessWidget {
  const FaithMissionApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const App();
  }
}
