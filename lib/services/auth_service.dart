import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../config/supabase_config.dart';
import '../models/user_model.dart';
import 'storage_service.dart';

final authServiceProvider = Provider<AuthService>((ref) {
  final service = AuthService(storageService: ref.read(storageServiceProvider));
  ref.onDispose(service.dispose);
  return service;
});

// Signed-in user (null when signed out). Emits again whenever the user's
// profile changes, so profile, role and tier updates reach the UI.
final currentUserProvider = StreamProvider<UserModel?>((ref) {
  return ref.watch(authServiceProvider).authStateChanges;
});

// Kept for existing callers; same as [currentUserProvider].
final authStateProvider = currentUserProvider;

/// Thrown by [AuthService.signUpWithEmailAndPassword] when the Supabase
/// project asks new users to confirm their email address first.
class EmailConfirmationRequired implements Exception {
  const EmailConfirmationRequired(this.email);
  final String email;

  @override
  String toString() =>
      'We sent a confirmation link to $email. Open it on this phone, then sign in.';
}

/// Accounts and sign-in, backed by Supabase Auth.
class AuthService {
  AuthService({required StorageService storageService})
      : _storage = storageService {
    _authSubscription = _auth.onAuthStateChange.listen(_onAuthEvent);
    final userId = _auth.currentUser?.id;
    if (userId != null) _ready = _loadUser(userId);
  }

  final StorageService _storage;
  sb.GoTrueClient get _auth => sb.Supabase.instance.client.auth;

  UserModel? _currentUser;
  Future<void>? _ready;
  final _controller = StreamController<UserModel?>.broadcast();
  final _passwordRecovery = StreamController<void>.broadcast();
  StreamSubscription<sb.AuthState>? _authSubscription;
  StreamSubscription<UserModel?>? _profileSubscription;

  /// Emits when the user opens a password-reset link; the app then asks
  /// for a new password.
  Stream<void> get passwordRecoveryRequests => _passwordRecovery.stream;

  void _emit(UserModel? user) {
    _currentUser = user;
    _controller.add(user);
  }

  Future<void> _onAuthEvent(sb.AuthState state) async {
    if (state.event == sb.AuthChangeEvent.passwordRecovery) {
      _passwordRecovery.add(null);
    }
    final userId = state.session?.user.id;
    if (userId == null) {
      _watchProfile(null);
      if (_currentUser != null) _emit(null);
      return;
    }
    if (_currentUser?.id != userId) await _loadUser(userId);
  }

  /// Loads the signed-in user's profile and follows its changes.
  Future<void> _loadUser(String userId) async {
    UserModel? user;
    try {
      user = await _storage.getUser(userId);
    } catch (_) {
      // Offline or the database isn't set up yet; fall back below.
    }
    user ??= _fallbackUser();
    _emit(user);
    _watchProfile(userId);
  }

  /// Used if the profile can't be loaded, so the app still opens.
  UserModel? _fallbackUser() {
    final user = _auth.currentUser;
    if (user == null) return null;
    final name = user.userMetadata?['display_name'] as String?;
    return UserModel(
      id: user.id,
      email: user.email ?? '',
      displayName: (name == null || name.isEmpty) ? (user.email ?? '').split('@').first : name,
      createdAt: DateTime.tryParse(user.createdAt),
    );
  }

  void _watchProfile(String? userId) {
    _profileSubscription?.cancel();
    _profileSubscription = null;
    if (userId == null) return;
    _profileSubscription = _storage.streamUser(userId).listen(
      (user) {
        if (user != null && _auth.currentUser?.id == userId) _emit(user);
      },
      onError: (_) {}, // Live updates are best-effort.
    );
  }

  /// Emits the current user (once it has loaded), then every sign-in,
  /// sign-out and profile change.
  Stream<UserModel?> get authStateChanges async* {
    if (_ready != null) await _ready;
    yield _currentUser;
    yield* _controller.stream;
  }

  UserModel? get currentUser => _currentUser;

  /// The signed-in user's ID, available as soon as the app starts.
  String? get currentUserId => _auth.currentUser?.id;

  bool get isLoggedIn => _auth.currentUser != null;

  /// Runs [action], turning Supabase errors into readable messages.
  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on sb.AuthException catch (e) {
      throw Exception(_friendly(e.message));
    } on sb.PostgrestException catch (e) {
      throw Exception(e.message);
    }
  }

  String _friendly(String message) {
    final m = message.toLowerCase();
    if (m.contains('invalid login credentials')) return 'Wrong email or password.';
    if (m.contains('email not confirmed')) {
      return 'Please confirm your email first: open the link we sent you.';
    }
    if (m.contains('already registered')) return 'An account with this email already exists.';
    return message;
  }

  /// Creates an account. Throws [EmailConfirmationRequired] when the user
  /// must confirm their email before signing in.
  Future<UserModel> signUpWithEmailAndPassword({
    required String email,
    required String password,
    required String displayName,
    String? photoUrl,
  }) =>
      _guard(() async {
        final response = await _auth.signUp(
          email: email,
          password: password,
          data: {'display_name': displayName},
          emailRedirectTo: SupabaseConfig.authRedirectUrl,
        );
        final user = response.user;
        if (user == null) throw Exception('Sign-up failed. Please try again.');
        if (response.session == null) throw EmailConfirmationRequired(email);
        await _loadUser(user.id);
        if (photoUrl != null) await updateProfile(photoUrl: photoUrl);
        return _currentUser!;
      });

  Future<UserModel> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) =>
      _guard(() async {
        final response = await _auth.signInWithPassword(email: email, password: password);
        await _loadUser(response.user!.id);
        return _currentUser!;
      });

  /// Opens Google sign-in in the browser. Needs the Google provider turned
  /// on in the Supabase dashboard (Authentication -> Sign In / Providers).
  /// The app signs in when the browser sends the user back.
  Future<void> signInWithGoogle() => _guard(() async {
        await _auth.signInWithOAuth(
          sb.OAuthProvider.google,
          redirectTo: SupabaseConfig.authRedirectUrl,
        );
      });

  Future<UserModel?> getUser(String userId) => _storage.getUser(userId);

  Future<void> updateProfile({
    String? displayName,
    String? photoUrl,
    String? bio,
  }) =>
      _guard(() async {
        final user = _currentUser;
        if (user == null) throw Exception('No user logged in');
        await _storage.updateUser(user.id, {
          'displayName': ?displayName,
          'photoUrl': ?photoUrl,
          'bio': ?bio,
        });
        _emit(user.copyWith(
          displayName: displayName ?? user.displayName,
          photoUrl: photoUrl ?? user.photoUrl,
          bio: bio ?? user.bio,
          updatedAt: DateTime.now(),
        ));
      });

  Future<void> updatePassword(String newPassword) =>
      _guard(() => _auth.updateUser(sb.UserAttributes(password: newPassword)));

  /// Emails a link that opens the app to choose a new password.
  Future<void> resetPassword(String email) => _guard(
      () => _auth.resetPasswordForEmail(email, redirectTo: SupabaseConfig.authRedirectUrl));

  /// Changes the account email (Supabase emails a confirmation link).
  Future<void> updateEmail(String newEmail) =>
      _guard(() => _auth.updateUser(sb.UserAttributes(email: newEmail),
          emailRedirectTo: SupabaseConfig.authRedirectUrl));

  Future<void> signOut() => _guard(() async {
        await _auth.signOut();
        _watchProfile(null);
        _emit(null);
      });

  /// Deletes the account and everything the user created.
  Future<void> deleteAccount() => _guard(() async {
        final userId = currentUserId;
        if (userId == null) throw Exception('No user logged in');
        await _storage.deleteUser(userId);
        await _auth.signOut();
        _watchProfile(null);
        _emit(null);
      });

  bool get isEmailVerified => _auth.currentUser?.emailConfirmedAt != null;

  Future<void> sendEmailVerification() => _guard(() async {
        final email = _auth.currentUser?.email;
        if (email == null) return;
        await _auth.resend(
            type: sb.OtpType.signup, email: email, emailRedirectTo: SupabaseConfig.authRedirectUrl);
      });

  /// Checks [password] by signing in again.
  Future<void> reauthenticateUser(String password) => _guard(() async {
        final email = _auth.currentUser?.email;
        if (email == null) throw Exception('No user logged in');
        await _auth.signInWithPassword(email: email, password: password);
      });

  void dispose() {
    _authSubscription?.cancel();
    _profileSubscription?.cancel();
    _controller.close();
    _passwordRecovery.close();
  }
}
