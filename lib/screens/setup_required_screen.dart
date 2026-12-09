import 'package:flutter/material.dart';

import '../config/supabase_config.dart';

/// Shown by builds made without Supabase connection details.
class SetupRequiredApp extends StatelessWidget {
  const SetupRequiredApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Faith Mission',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2196F3), useMaterial3: true),
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.cloud_off, size: 56, color: Color(0xFF2196F3)),
                const SizedBox(height: 24),
                Text('Almost ready', style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: 12),
                Text(
                  SupabaseConfig.usesSecretKey
                      ? 'This copy of Faith Mission was built with a secret Supabase key '
                          '(service_role or sb_secret_...). That key unlocks all of your data, '
                          'so it must never be inside an app.\n\n'
                          'Build it again with the anon or publishable key instead '
                          '(see SUPABASE_SETUP.md in the source code):\n'
                      : 'This copy of Faith Mission was built without a Supabase project, '
                          'so it has nowhere to keep accounts, posts and chats.\n\n'
                          'Build it again with your project\'s URL and anon key '
                          '(see SUPABASE_SETUP.md in the source code):\n',
                ),
                const SelectableText(
                  'flutter build apk --release \\\n'
                  '  --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co \\\n'
                  '  --dart-define=SUPABASE_ANON_KEY=YOUR-ANON-KEY',
                  style: TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
