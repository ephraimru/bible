import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../config/supabase_config.dart';
import '../models/user_model.dart';
import 'local_storage_service.dart';
import 'progress_sync_service.dart';

/// The Supabase client. Overridden in `main.dart` (and in tests).
final supabaseClientProvider = Provider<sb.SupabaseClient>((ref) => sb.Supabase.instance.client);

final authServiceProvider = Provider<AuthService>((ref) {
  final service = AuthService(
    client: ref.read(supabaseClientProvider),
    localStorageService: ref.read(localStorageServiceProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

final authStateProvider = StreamProvider<UserModel?>((ref) async* {
  final auth = ref.watch(authServiceProvider);
  yield auth.currentUser;
  yield* auth.authStateChanges;
});

/// Live view of the device's copy of a user record.
final _userRecordProvider = StreamProvider.family<UserModel?, String>((ref, userId) {
  return ref.read(localStorageServiceProvider).streamUser(userId);
});

/// The signed-in user, kept up to date as their profile changes.
final currentUserProvider = Provider<UserModel?>((ref) {
  final authState = ref.watch(authStateProvider);
  final signedIn = authState.hasValue ? authState.value : ref.read(authServiceProvider).currentUser;
  if (signedIn == null) return null;
  return ref.watch(_userRecordProvider(signedIn.id)).value ?? signedIn;
});

/// Thrown for problems the user can fix (wrong password, email taken, ...).
class AuthException implements Exception {
  AuthException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Sign-up worked, but the project requires confirming the email first.
class EmailConfirmationRequired extends AuthException {
  EmailConfirmationRequired(String email)
      : super('We sent a confirmation link to $email. Open it on this phone, then log in.');
}

/// Accounts with Supabase Auth (email and password).
///
/// Each account has a public profile row in `bible.profiles` (name, title,
/// bio, role, follower count; never the email), created by the app on first
/// sign-in, and a copy on the device that the offline features use. Sign-in
/// accounts may be shared with another app on the same Supabase project.
///
/// Bishop status, follower counts and the paid flag are controlled by the
/// database (admin or 1,000 followers) and only flow to the device. Name,
/// bio, title and the reading-based roles flow from the device.
class AuthService {
  AuthService({
    required sb.SupabaseClient client,
    required LocalStorageService localStorageService,
    bool? isBackendConfigured,
  })  : _client = client,
        _storage = localStorageService,
        isBackendConfigured = isBackendConfigured ?? SupabaseConfig.isConfigured,
        _progressSync = ProgressSyncService(client, localStorageService) {
    final user = _client.auth.currentUser;
    if (user != null) _currentUser = _storage.getUserSync(user.id);
    _authSub = _client.auth.onAuthStateChange.listen(
      (state) => _onAuthChanged(state.event, state.session?.user),
      onError: (Object e) => debugPrint('Auth state error: $e'),
    );
  }

  static const int minPasswordLength = 6;
  static const bool isGoogleSignInAvailable = false;

  /// False in builds made before a Supabase project was connected: sign-in
  /// then explains that online accounts aren't available yet.
  final bool isBackendConfigured;

  final sb.SupabaseClient _client;
  final LocalStorageService _storage;
  final ProgressSyncService _progressSync;
  final _authStateController = StreamController<UserModel?>.broadcast();
  final _passwordRecoveryController = StreamController<void>.broadcast();

  StreamSubscription<sb.AuthState>? _authSub;
  StreamSubscription<List<Map<String, dynamic>>>? _remoteSub;
  StreamSubscription<UserModel?>? _localSub;
  UserModel? _currentUser;
  String? _syncingUid;

  Stream<UserModel?> get authStateChanges => _authStateController.stream;

  /// Fires when the user opened a password-reset link: show "set a new
  /// password".
  Stream<void> get passwordRecovery => _passwordRecoveryController.stream;

  UserModel? get currentUser => _currentUser;
  String? get currentUserId => _client.auth.currentUser?.id;
  bool get isLoggedIn => _client.auth.currentUser != null;

  void _requireBackend() {
    if (!isBackendConfigured) {
      throw AuthException(
        'Online accounts are not set up in this version yet. '
        'Please install the latest version of the app.',
      );
    }
  }

  // ------------------------------------------------------------ session

  Future<void> _onAuthChanged(sb.AuthChangeEvent event, sb.User? user) async {
    if (event == sb.AuthChangeEvent.passwordRecovery) {
      _passwordRecoveryController.add(null);
    }
    if (user == null) {
      await _stopSync();
      _setCurrentUser(null);
      return;
    }
    if (_syncingUid == user.id && _currentUser?.id == user.id) return; // token refresh etc.
    await _stopSync();
    _setCurrentUser(await _ensureLocalUser(user));
    _startProfileSync(user.id);
    // Progress rows reference the profile, so start syncing once it exists.
    final uid = user.id;
    unawaited(_ensureRemoteProfile(uid).then((_) async {
      if (_syncingUid == uid) await _progressSync.start(uid);
    }));
  }

  Future<void> _stopSync() async {
    _syncingUid = null;
    _profileFuture = null;
    _profileUid = null;
    await _remoteSub?.cancel();
    await _localSub?.cancel();
    _remoteSub = null;
    _localSub = null;
    await _progressSync.stop();
  }

  void _setCurrentUser(UserModel? user) {
    _currentUser = user;
    if (!_authStateController.isClosed) _authStateController.add(user);
  }

  Future<UserModel> _ensureLocalUser(sb.User user, {String? displayName}) async {
    final existing = await _storage.getUser(user.id);
    if (existing != null) return existing;
    final now = DateTime.now();
    final metaName = user.userMetadata?['display_name'] as String?;
    final created = UserModel(
      id: user.id,
      email: user.email ?? '',
      displayName: displayName ?? metaName ?? (user.email ?? 'Friend').split('@').first,
      createdAt: now,
      updatedAt: now,
    );
    await _storage.createUser(created);
    return created;
  }

  /// Creates the member's Faith Mission profile if they don't have one yet:
  /// on first sign-in, or when someone who already has an account in another
  /// app on the same Supabase project signs in here.
  Future<void> _ensureRemoteProfile(String uid) {
    // Sign-up, sign-in and the session listener all ask for this at once;
    // share one request instead of racing.
    if (_profileUid == uid && _profileFuture != null) return _profileFuture!;
    _profileUid = uid;
    return _profileFuture = _createRemoteProfile(uid).then((ok) {
      if (!ok && _profileUid == uid) _profileFuture = null; // retry next time
    });
  }

  String? _profileUid;
  Future<void>? _profileFuture;

  Future<bool> _createRemoteProfile(String uid) async {
    try {
      final existing = await _client.from('profiles').select('id').eq('id', uid).maybeSingle();
      if (existing != null) return true;
      final local = await _storage.getUser(uid);
      await _client.from('profiles').upsert({
        'id': uid,
        'display_name': (local?.displayName.trim().isNotEmpty ?? false)
            ? local!.displayName.trim()
            : (_client.auth.currentUser?.email ?? 'Member').split('@').first,
        if (local?.bio != null) 'bio': local!.bio,
        if (local?.chosenTitle != null) 'chosen_title': local!.chosenTitle,
      }, onConflict: 'id', ignoreDuplicates: true); // another device may have just created it
      return true;
    } catch (e) {
      debugPrint('Could not create profile: $e');
      return false;
    }
  }

  void _startProfileSync(String uid) {
    _syncingUid = uid;
    unawaited(_ensureRemoteProfile(uid));

    // Database -> device
    _remoteSub = _client
        .from('profiles')
        .stream(primaryKey: ['id'])
        .eq('id', uid)
        .listen((rows) async {
      if (rows.isEmpty) return;
      final local = await _storage.getUser(uid);
      if (local == null) return;
      final data = rows.first;
      final followers = (data['followers_count'] as num?)?.toInt() ?? 0;
      final remoteRole = UserRole.values.asNameMap()[data['role']] ?? UserRole.believer;

      final updates = <String, dynamic>{};
      if ((remoteRole == UserRole.bishop) != (local.role == UserRole.bishop)) {
        updates['role'] = remoteRole;
      }
      if (followers != local.followersCount) updates['followersCount'] = followers;
      if ((data['has_paid_to_skip_ladder'] == true) != local.hasPaidToSkipLadder) {
        updates['hasPaidToSkipLadder'] = data['has_paid_to_skip_ladder'] == true;
      }
      if ((data['can_post_on_blog'] == true) != local.canPostOnBlog) {
        updates['canPostOnBlog'] = data['can_post_on_blog'] == true;
      }
      const fields = {'display_name': 'displayName', 'bio': 'bio', 'chosen_title': 'chosenTitle'};
      final localJson = local.toJson();
      fields.forEach((column, field) {
        final remote = data[column];
        if (remote is String && remote.isNotEmpty && remote != localJson[field]) updates[field] = remote;
      });
      await _syncJourney(uid, followers: followers, role: remoteRole);
      if (updates.isNotEmpty) await _storage.updateUser(uid, updates);
      if (uid == currentUserId) _setCurrentUser(await _storage.getUser(uid));
    }, onError: (Object e) => debugPrint('Profile sync failed: $e'));

    // Device -> database (name, bio, title, reading role)
    _localSub = _storage.streamUser(uid).skip(1).listen((local) async {
      if (local == null) return;
      try {
        final row = await _client.from('profiles').select().eq('id', uid).maybeSingle();
        if (row == null) return;
        final changes = <String, dynamic>{
          if (row['display_name'] != local.displayName) 'display_name': local.displayName,
          if (row['bio'] != local.bio) 'bio': local.bio,
          if (row['chosen_title'] != local.chosenTitle) 'chosen_title': local.chosenTitle,
          if (row['role'] != 'bishop' && local.role != UserRole.bishop && row['role'] != local.role.name)
            'role': local.role.name,
        };
        if (changes.isNotEmpty) await _client.from('profiles').update(changes).eq('id', uid);
      } catch (e) {
        debugPrint('Profile upload failed: $e');
      }
    });
  }

  /// Keeps the faith journey's follower count and Bishop status in step with
  /// the public profile, so progress screens show them.
  Future<void> _syncJourney(String uid, {required int followers, required UserRole role}) async {
    final journey = await _storage.getFaithJourney(uid);
    if (journey == null) return;
    final bishop = role == UserRole.bishop;
    final updates = <String, dynamic>{
      if (journey.followerCount != followers) 'followerCount': followers,
      if (bishop && journey.currentRole != UserRole.bishop) ...{
        'currentRole': UserRole.bishop,
        'hasReachedBishop': true,
        'canPostOnBlog': true,
      },
      // Bishop was withdrawn by the admin: fall back to the published role.
      if (!bishop && journey.currentRole == UserRole.bishop) ...{
        'currentRole': role,
        'canPostOnBlog': false,
      },
    };
    if (updates.isNotEmpty) await _storage.updateFaithJourney(uid, updates);
  }

  // ------------------------------------------------------------- errors

  static AuthException _friendly(Object e) {
    if (e is AuthException) return e;
    if (e is sb.AuthRetryableFetchException) {
      return AuthException('No internet connection. Please check your connection and try again');
    }
    if (e is sb.AuthException) {
      final code = e.code ?? '';
      final message = e.message.toLowerCase();
      if (code == 'invalid_credentials' || message.contains('invalid login credentials')) {
        return AuthException('Incorrect email or password');
      }
      if (code == 'user_already_exists' || message.contains('already registered')) {
        return AuthException('An account with this email already exists');
      }
      if (code == 'email_not_confirmed' || message.contains('email not confirmed')) {
        return AuthException('Please confirm your email first: open the link we sent you, then log in');
      }
      if (code == 'weak_password' || message.contains('password should be')) {
        return AuthException('Password must be at least $minPasswordLength characters');
      }
      if (code == 'email_address_invalid' || message.contains('invalid format')) {
        return AuthException('Please enter a valid email address');
      }
      if (code.startsWith('over_') || e.statusCode == '429') {
        return AuthException('Too many attempts. Please wait a moment and try again');
      }
      return AuthException(e.message);
    }
    return AuthException('Something went wrong. Please check your connection and try again');
  }

  // ---------------------------------------------------------- public API

  Future<UserModel> signUpWithEmailAndPassword({
    required String email,
    required String password,
    required String displayName,
    String? photoUrl,
  }) async {
    _requireBackend();
    final name = displayName.trim();
    if (name.isEmpty) throw AuthException('Please enter your name');
    if (password.length < minPasswordLength) {
      throw AuthException('Password must be at least $minPasswordLength characters');
    }
    final sb.AuthResponse response;
    try {
      response = await _client.auth.signUp(
        email: email.trim(),
        password: password,
        data: {'display_name': name, 'app': SupabaseConfig.appTag},
        emailRedirectTo: kIsWeb ? null : SupabaseConfig.authRedirectUrl,
      );
    } catch (e) {
      throw _friendly(e);
    }
    final user = response.user;
    if (response.session == null || user == null) {
      throw EmailConfirmationRequired(email.trim());
    }
    await _ensureLocalUser(user, displayName: name);
    await _storage.updateUser(user.id, {'displayName': name});
    await _ensureRemoteProfile(user.id);
    final local = (await _storage.getUser(user.id))!;
    _setCurrentUser(local);
    return local;
  }

  Future<UserModel> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    _requireBackend();
    try {
      final response = await _client.auth.signInWithPassword(email: email.trim(), password: password);
      final local = await _ensureLocalUser(response.user!);
      await _ensureRemoteProfile(response.user!.id);
      _setCurrentUser(local);
      return local;
    } catch (e) {
      throw _friendly(e);
    }
  }

  Future<UserModel> signInWithGoogle() async {
    throw AuthException('Google sign-in is not available yet');
  }

  Future<UserModel?> getUser(String userId) => _storage.getUser(userId);

  Future<void> updateProfile({String? displayName, String? photoUrl, String? bio}) async {
    final uid = currentUserId;
    if (uid == null) throw AuthException('No user logged in');
    await _storage.updateUser(uid, {
      if (displayName != null) 'displayName': displayName.trim(),
      if (photoUrl != null) 'photoUrl': photoUrl,
      if (bio != null) 'bio': bio,
    });
    _setCurrentUser(await _storage.getUser(uid));
  }

  /// Changes the password after checking the current one.
  Future<void> updatePassword({required String currentPassword, required String newPassword}) async {
    final email = _client.auth.currentUser?.email;
    if (email == null) throw AuthException('No user logged in');
    if (newPassword.length < minPasswordLength) {
      throw AuthException('Password must be at least $minPasswordLength characters');
    }
    try {
      await _client.auth.signInWithPassword(email: email, password: currentPassword);
    } catch (e) {
      final friendly = _friendly(e);
      throw friendly.message == 'Incorrect email or password'
          ? AuthException('Current password is incorrect')
          : friendly;
    }
    await setNewPassword(newPassword);
  }

  /// Sets a new password; used after opening a password-reset link.
  Future<void> setNewPassword(String newPassword) async {
    if (newPassword.length < minPasswordLength) {
      throw AuthException('Password must be at least $minPasswordLength characters');
    }
    try {
      await _client.auth.updateUser(sb.UserAttributes(password: newPassword));
    } catch (e) {
      throw _friendly(e);
    }
  }

  /// Emails a link that opens the app to set a new password.
  Future<void> resetPassword(String email) async {
    _requireBackend();
    try {
      await _client.auth.resetPasswordForEmail(
        email.trim(),
        redirectTo: kIsWeb ? null : SupabaseConfig.authRedirectUrl,
      );
    } catch (e) {
      throw _friendly(e);
    }
  }

  Future<void> signOut() async {
    await _progressSync.flush();
    await _client.auth.signOut();
  }

  /// Deletes the account and everything linked to it (profile, posts,
  /// comments, messages, follows, notifications, progress backup), and this
  /// device's copy.
  Future<void> deleteAccount() async {
    final uid = currentUserId;
    if (uid == null) throw AuthException('No user logged in');
    await _stopSync();
    try {
      await _client.rpc('delete_account');
    } catch (e) {
      throw AuthException('Could not delete your account. Check your connection and try again');
    }
    try {
      await _client.auth.signOut();
    } catch (_) {
      // The account is gone; the local session is cleared either way.
    }
    await _storage.deleteUser(uid);
    await _storage.deleteCredentials(uid);
    await _storage.deleteFaithJourney(uid);
    await _storage.deleteReadingHabit(uid);
    _setCurrentUser(null);
  }

  bool get isEmailVerified => _client.auth.currentUser?.emailConfirmedAt != null;

  void dispose() {
    _stopSync();
    _authSub?.cancel();
    _authStateController.close();
    _passwordRecoveryController.close();
  }
}
