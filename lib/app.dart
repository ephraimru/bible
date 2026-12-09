import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'config/router.dart';
import 'config/theme.dart';
import 'services/auth_service.dart';
import 'services/faith_journey_service.dart';
import 'services/inbox_service.dart';
import 'services/notification_service.dart';

class App extends ConsumerStatefulWidget {
  const App({super.key});

  @override
  ConsumerState<App> createState() => _AppState();
}

class _AppState extends ConsumerState<App> {
  StreamSubscription<void>? _recoverySub;
  String? _alertsFor;

  @override
  void initState() {
    super.initState();
    // Tapping a phone notification opens the screen it is about.
    NotificationService.onOpenRoute = (route) => ref.read(routerProvider).go(route);
    // Opening a password-reset link: ask for the new password.
    _recoverySub = ref.read(authServiceProvider).passwordRecovery.listen(
          (_) => ref.read(routerProvider).go('/reset-password'),
        );
    _initializeServices();
  }

  @override
  void dispose() {
    _recoverySub?.cancel();
    NotificationService.onOpenRoute = null;
    super.dispose();
  }

  Future<void> _initializeServices() async {
    // Local notifications aren't supported on every platform (e.g. web), and a
    // failure here must never stop the app from starting.
    if (kIsWeb) return;
    try {
      await ref.read(notificationServiceProvider).initialize();
      final userId = ref.read(authServiceProvider).currentUserId;
      if (userId != null) {
        await ref.read(notificationServiceProvider).setupDefaultReadingReminders(userId);
        await ref.read(faithJourneyServiceProvider).setupReadingReminders(userId);
      }
    } catch (e, st) {
      debugPrint('Notification setup failed: $e\n$st');
    }
  }

  /// New followers, comments and messages appear as phone notifications
  /// while the app is open or recently used.
  void _updatePhoneAlerts(String? uid) {
    if (uid == _alertsFor) return;
    _alertsFor = uid;
    final inbox = ref.read(inboxServiceProvider);
    if (uid == null) {
      inbox.stopPhoneAlerts();
    } else {
      inbox.startPhoneAlerts(uid);
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = ref.watch(authStateProvider).value?.id ?? ref.read(authServiceProvider).currentUserId;
    WidgetsBinding.instance.addPostFrameCallback((_) => _updatePhoneAlerts(uid));
    return MaterialApp.router(
      title: 'Faith Mission',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeMode.light,
      routerConfig: ref.watch(routerProvider),
    );
  }
}
