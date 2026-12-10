// Integration tests against a local Supabase (`supabase start` from the repo
// root, then `supabase db reset` to apply supabase/migrations).
// They are skipped automatically when no local Supabase is running.
//
// The keys below are the fixed, public demo keys that every local Supabase
// install uses; they are not secrets. Override with SUPABASE_TEST_URL,
// SUPABASE_TEST_ANON_KEY and SUPABASE_TEST_SERVICE_KEY.
@Tags(['supabase'])
library;

import 'dart:async';
import 'dart:io';

import 'package:faith_mission_app/config/supabase_config.dart';
import 'package:faith_mission_app/models/blog_model.dart';
import 'package:faith_mission_app/models/faith_journey_model.dart';
import 'package:faith_mission_app/models/user_model.dart';
import 'package:faith_mission_app/services/auth_service.dart';
import 'package:faith_mission_app/services/community_service.dart';
import 'package:faith_mission_app/services/inbox_service.dart';
import 'package:faith_mission_app/services/local_storage_service.dart';
import 'package:faith_mission_app/services/notification_service.dart';
import 'package:faith_mission_app/services/social_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'helpers/test_storage.dart';

final _url = Platform.environment['SUPABASE_TEST_URL'] ?? 'http://127.0.0.1:54321';
final _anon = Platform.environment['SUPABASE_TEST_ANON_KEY'] ??
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6ImFub24iLCJleHAiOjE5ODM4MTI5OTZ9.CRXP1A7WOeoJeXxjNni43kdQwgnWNReilDMblYTn_I0';
final _service = Platform.environment['SUPABASE_TEST_SERVICE_KEY'] ??
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZS1kZW1vIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImV4cCI6MTk4MzgxMjk5Nn0.EGIM96RAZx35lJzdJsyH-qQwv8Hdp7fsn3W0YpN81IU';

sb.SupabaseClient _client([String? key]) => sb.SupabaseClient(
      _url,
      key ?? _anon,
      authOptions: const sb.AuthClientOptions(authFlowType: sb.AuthFlowType.implicit),
      postgrestOptions: const sb.PostgrestClientOptions(schema: SupabaseConfig.schema),
    );

Future<bool> _supabaseRunning() async {
  try {
    final r = await HttpClient().getUrl(Uri.parse('$_url/auth/v1/health')).then((r) {
      r.headers.set('apikey', _anon);
      return r.close();
    }).timeout(const Duration(seconds: 3));
    return r.statusCode == 200;
  } catch (_) {
    return false;
  }
}

final _run = DateTime.now().millisecondsSinceEpoch;
String _email(String name) => '$name.$_run@example.com';

/// Signs up a member on its own client (with their Faith Mission profile, as
/// the app creates it) and returns it with their id.
Future<(sb.SupabaseClient, String)> _member(String name) async {
  final client = _client();
  final res = await client.auth.signUp(
    email: _email(name),
    password: 'test-password-1',
    data: {'display_name': name, 'app': SupabaseConfig.appTag},
  );
  await client.from('profiles').upsert({'id': res.user!.id, 'display_name': name}, onConflict: 'id', ignoreDuplicates: true);
  return (client, res.user!.id);
}

/// Waits until [stream] emits a value matching [test].
Future<T> _until<T>(Stream<T> stream, bool Function(T) test, [String step = '']) => stream
    .firstWhere(test)
    .timeout(const Duration(seconds: 20), onTimeout: () => throw TimeoutException('Timed out waiting for: $step'));

void main() {
  late bool running;
  late sb.SupabaseClient admin;

  setUpAll(() async {
    // Real network access (flutter_test's widget binding would fake it).
    HttpOverrides.global = null;
    running = await _supabaseRunning();
    admin = _client(_service);
  });

  void live(String description, Future<void> Function() body) {
    test(description, () async {
      if (!running) {
        markTestSkipped('No local Supabase at $_url');
        return;
      }
      await body();
    }, timeout: const Timeout(Duration(minutes: 1)));
  }

  group('accounts', () {
    late LocalStorageService storage;
    setUp(() async => storage = await createTestStorage());
    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 800)); // in-flight sync writes
      await disposeTestStorage();
    });

    live('sign-up creates a public profile (no email) and the device copy', () async {
      final auth = AuthService(client: _client(), localStorageService: storage, isBackendConfigured: true);
      final user = await auth.signUpWithEmailAndPassword(
        email: _email('ruth'), password: 'whither-thou-goest', displayName: 'Ruth');
      expect(auth.currentUserId, user.id);
      final row = await admin.from('profiles').select().eq('id', user.id).single();
      expect(row['display_name'], 'Ruth');
      expect(row['role'], 'believer');
      expect(row.containsKey('email'), isFalse);
      expect((await storage.getUser(user.id))!.displayName, 'Ruth');
      auth.dispose();
    });

    live('wrong passwords and duplicate emails are explained', () async {
      final auth = AuthService(client: _client(), localStorageService: storage, isBackendConfigured: true);
      await auth.signUpWithEmailAndPassword(email: _email('paul'), password: 'tarsus-123', displayName: 'Paul');
      await auth.signOut();
      expect(
        () => auth.signInWithEmailAndPassword(email: _email('paul'), password: 'wrong-pass'),
        throwsA(isA<AuthException>().having((e) => e.message, 'message', 'Incorrect email or password')),
      );
      final again = AuthService(client: _client(), localStorageService: storage, isBackendConfigured: true);
      expect(
        () => again.signUpWithEmailAndPassword(email: _email('paul'), password: 'tarsus-123', displayName: 'P'),
        throwsA(isA<AuthException>()),
      );
      auth.dispose();
      again.dispose();
    });

    live('Bishop granted in the dashboard reaches the device', () async {
      final auth = AuthService(client: _client(), localStorageService: storage, isBackendConfigured: true);
      final user = await auth.signUpWithEmailAndPassword(
        email: _email('timothy'), password: 'lois-eunice', displayName: 'Timothy');
      await Future<void>.delayed(const Duration(seconds: 1));
      await admin.from('profiles').update({'role': 'bishop'}).eq('id', user.id);
      await _until(storage.streamUser(user.id), (u) => u?.role == UserRole.bishop);
      auth.dispose();
    });

    live('someone with an account from the other app on this project gets a fresh profile, and keeps that account', () async {
      // Created outside Faith Mission (no app tag), e.g. by Gohamba's app.
      final created = await admin.auth.admin.createUser(sb.AdminUserAttributes(
        email: _email('gohamba-user'), password: 'other-app-pass', emailConfirm: true));
      final uid = created.user!.id;
      expect(await admin.from('profiles').select().eq('id', uid), isEmpty);

      final auth = AuthService(client: _client(), localStorageService: storage, isBackendConfigured: true);
      await auth.signInWithEmailAndPassword(email: _email('gohamba-user'), password: 'other-app-pass');
      final row = await admin.from('profiles').select().eq('id', uid).single();
      expect(row['role'], 'believer');

      await auth.deleteAccount();
      expect(await admin.from('profiles').select().eq('id', uid), isEmpty);
      final stillThere = await admin.auth.admin.getUserById(uid);
      expect(stillThere.user?.id, uid, reason: 'the other app keeps its sign-in account');
      auth.dispose();
    });

    live('deleting the account removes it and its data', () async {
      final auth = AuthService(client: _client(), localStorageService: storage, isBackendConfigured: true);
      final user = await auth.signUpWithEmailAndPassword(
        email: _email('demas'), password: 'loved-world', displayName: 'Demas');
      await auth.deleteAccount();
      final rows = await admin.from('profiles').select().eq('id', user.id);
      expect(rows, isEmpty);
      expect(await storage.getUser(user.id), isNull);
      // Created by Faith Mission, so the sign-in account is deleted too.
      expect(
        () => admin.auth.admin.getUserById(user.id),
        throwsA(isA<sb.AuthException>()),
      );
      auth.dispose();
    });
  });

  group('blog, following, chat and notifications', () {
    live('a full community flow between two members', () async {
      final (ruthClient, ruthId) = await _member('ruth2');
      final (paulClient, paulId) = await _member('paul2');
      final ruth = UserModel(id: ruthId, email: _email('ruth2'), displayName: 'Ruth');
      final paul = UserModel(id: paulId, email: _email('paul2'), displayName: 'Paul', chosenTitle: 'Bishop');
      final ruthCommunity = CommunityService(ruthClient);
      final paulCommunity = CommunityService(paulClient);
      final ruthSocial = SocialService(ruthClient);
      final paulInbox = InboxService(paulClient, await createTestStorage(), NotificationService(localStorageService: LocalStorageService()));
      final ruthInbox = InboxService(ruthClient, LocalStorageService(), NotificationService(localStorageService: LocalStorageService()));

      // Only Bishops publish
      expect(
        () => ruthCommunity.createPost(author: ruth, title: 'Hi', content: 'Grace', category: BlogCategory.devotionals),
        throwsA(isA<sb.PostgrestException>()),
      );
      await admin.from('profiles').update({'role': 'bishop'}).eq('id', paulId);
      final postId = await paulCommunity.createPost(
          author: paul, title: 'Rejoice', content: 'Rejoice in the Lord always.', category: BlogCategory.devotionals);

      // Ruth sees the post live, likes it and comments
      final posts = await _until(ruthCommunity.watchPosts(), (p) => p.any((x) => x.id == postId), 'post appears for Ruth');
      expect(posts.firstWhere((p) => p.id == postId).authorName, 'Bishop Paul');
      await ruthCommunity.setPostLiked(postId, ruthId, true);
      await ruthCommunity.addComment(postId: postId, author: ruth, content: 'Amen!');
      final post = await _until(paulCommunity.watchPost(postId), (p) => p != null && p.likes == 1 && p.comments == 1, 'like and comment counted');
      expect(post!.likedBy, [ruthId]);
      expect((await _until(paulCommunity.watchComments(postId), (c) => c.isNotEmpty, 'comment visible')).single.content, 'Amen!');

      // Ruth follows Paul: count, and Paul's notifications
      await ruthSocial.follow(me: ruthId, target: paulId);
      expect((await _until(ruthSocial.watchProfile(paulId), (p) => p?.followersCount == 1, 'follower counted'))!.followersCount, 1);
      expect(await _until(ruthSocial.watchIsFollowing(me: ruthId, target: paulId), (v) => v, 'following state'), isTrue);
      final paulItems = await _until(paulInbox.watchInbox(paulId), (i) => i.length >= 2, 'Paul notified');
      expect(paulItems.map((i) => i.type).toSet(), {'follow', 'comment'});
      expect(paulItems.firstWhere((i) => i.type == 'comment').title, 'Ruth commented on your post');
      expect(paulItems.firstWhere((i) => i.type == 'follow').route, '/member/$ruthId');

      // Chat: Ruth turns on the Prayer room bell; Paul's messages are grouped
      await ruthInbox.setRoomSubscribed(ruthId, 'prayer', true);
      expect(await _until(ruthInbox.watchRoomSubscriptions(ruthId), (s) => s.contains('prayer'), 'room bell on'), {'prayer'});
      // Earlier runs' messages stay in the rooms, so this run's are tagged.
      final first = 'Pray for Corinth #$_run', second = 'And for Ephesus #$_run';
      await paulCommunity.sendMessage(roomId: 'prayer', sender: paul, content: first);
      await paulCommunity.sendMessage(roomId: 'prayer', sender: paul, content: second);
      await paulCommunity.sendMessage(roomId: 'general', sender: paul, content: 'Hello all #$_run');
      final ruthItems = await _until(ruthInbox.watchInbox(ruthId), (i) => i.any((x) => x.count == 2), 'grouped message notification');
      final grouped = ruthItems.single;
      expect(grouped.title, '2 new messages in Prayer Requests');
      expect(grouped.body, 'Bishop Paul: $second');
      expect(grouped.route, '/chat/room/prayer');
      final all = await _until(ruthCommunity.watchMessages('prayer'),
          (m) => m.any((x) => x.content == second), 'messages visible');
      final messages = all.where((m) => m.content.endsWith('#$_run')).toList();
      expect(messages.map((m) => m.content), [first, second], reason: 'oldest first');

      // Reading them clears the badge
      await ruthInbox.markAllRead(ruthId);
      await _until(ruthInbox.watchInbox(ruthId), (i) => i.every((x) => x.read), 'marked read');

      // Unfollow; report
      await ruthSocial.unfollow(me: ruthId, target: paulId);
      await _until(ruthSocial.watchProfile(paulId), (p) => p?.followersCount == 0, 'unfollow counted');
      await ruthCommunity.report(
          reporterId: ruthId, contentPath: CommunityService.messagePath('prayer', messages.first.id), reason: 'Spam');
      expect(await admin.from('reports').select().eq('reporter_id', ruthId), hasLength(1));
      await disposeTestStorage();
    });
  });

  group('progress sync', () {
    late LocalStorageService storage;
    setUp(() async => storage = await createTestStorage());
    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 800)); // in-flight sync writes
      await disposeTestStorage();
    });

    live('reading on one phone reaches the account, and another phone\'s reading comes back', () async {
      final auth = AuthService(client: _client(), localStorageService: storage, isBackendConfigured: true);
      final user = await auth.signUpWithEmailAndPassword(
        email: _email('lydia'), password: 'purple-cloth', displayName: 'Lydia');
      await storage.createFaithJourney(FaithJourney(userId: user.id, currentRole: UserRole.believer));
      await Future<void>.delayed(const Duration(seconds: 1));

      // This phone reads John 3
      await storage.updateFaithJourney(user.id, {'chaptersCompleted': ['John 3'], 'chaptersRead': 1});
      await auth.signOut(); // flushes pending progress
      final saved = await admin.from('progress').select('data').eq('user_id', user.id).single();
      expect((saved['data']['journey'] as Map)['chaptersCompleted'], ['John 3']);

      // Another phone (a fresh device copy) signs in and gets it
      auth.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      await disposeTestStorage();
      storage = await createTestStorage();
      final phone2 = AuthService(client: _client(), localStorageService: storage, isBackendConfigured: true);
      await phone2.signInWithEmailAndPassword(email: _email('lydia'), password: 'purple-cloth');
      final journey = await _until(storage.streamFaithJourney(user.id), (j) => j?.chaptersCompleted.contains('John 3') ?? false);
      expect(journey!.chaptersRead, 1);

      // That phone saves a verse; the first phone's copy is replaced live
      final data = Map<String, dynamic>.from(saved['data'] as Map)..['savedVerseIds'] = ['John.3.16'];
      await admin.from('progress').update({'data': data}).eq('user_id', user.id);
      await _until(storage.streamUser(user.id), (u) => u?.savedVerseIds.contains('John.3.16') ?? false);
      phone2.dispose();
    });
  });
}
