// Runs the app's auth and storage services against a real Supabase project
// (or a local Supabase stack) to check supabase/setup.sql and the app agree.
//
//   SUPABASE_TEST_URL=http://localhost:54321 SUPABASE_TEST_ANON_KEY=... \
//     flutter test test/supabase_integration_test.dart
//
// It creates two throwaway accounts (and deletes them again). Email
// confirmation must be off in the project used for this test. Skipped when
// the variables are not set.
import 'dart:io';

import 'package:faith_mission_app/models/blog_model.dart';
import 'package:faith_mission_app/models/chat_model.dart';
import 'package:faith_mission_app/models/faith_journey_model.dart';
import 'package:faith_mission_app/models/user_model.dart';
import 'package:faith_mission_app/services/auth_service.dart';
import 'package:faith_mission_app/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _MemoryAsyncStorage extends GotrueAsyncStorage {
  final _values = <String, String>{};
  @override
  Future<String?> getItem({required String key}) async => _values[key];
  @override
  Future<void> removeItem({required String key}) async => _values.remove(key);
  @override
  Future<void> setItem({required String key, required String value}) async =>
      _values[key] = value;
}

void main() {
  final url = Platform.environment['SUPABASE_TEST_URL'];
  final anonKey = Platform.environment['SUPABASE_TEST_ANON_KEY'];
  final skip = (url == null || anonKey == null) ? 'Set SUPABASE_TEST_URL and SUPABASE_TEST_ANON_KEY' : null;

  late StorageService storage;
  late AuthService auth;
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final aliceEmail = 'alice$stamp@example.com';
  final bobEmail = 'bob$stamp@example.com';
  const password = 'test-password-123';

  setUpAll(() async {
    if (skip != null) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null; // allow real network calls
    await Supabase.initialize(
      url: url!,
      anonKey: anonKey!,
      authOptions: FlutterAuthClientOptions(
        localStorage: const EmptyLocalStorage(),
        pkceAsyncStorage: _MemoryAsyncStorage(),
        detectSessionInUri: false,
      ),
    );
    storage = StorageService();
    auth = AuthService(storageService: storage);
  });

  test('accounts, blog, chat and privacy rules work end to end', () async {
    // --- Alice signs up and gets a profile from the server.
    final alice = await auth.signUpWithEmailAndPassword(
        email: aliceEmail, password: password, displayName: 'Alice');
    expect(alice.displayName, 'Alice');
    expect(alice.email, aliceEmail);
    expect(auth.currentUserId, alice.id);

    // Profile edits stick, but server-managed fields can't be forged.
    await auth.updateProfile(bio: 'Hello there');
    await storage.updateUser(alice.id, {'followersCount': 999, 'role': UserRole.bishop});
    var aliceProfile = (await storage.getUser(alice.id))!;
    expect(aliceProfile.bio, 'Hello there');
    expect(aliceProfile.followersCount, 0);
    expect(aliceProfile.role, UserRole.believer);
    expect(aliceProfile.email, aliceEmail);

    // Private faith journey.
    await storage.createFaithJourney(FaithJourney(
        userId: alice.id, currentRole: UserRole.believer, startedAt: DateTime.now()));
    await storage.updateFaithJourney(alice.id, {'totalDaysRead': 3});
    expect((await storage.getFaithJourney(alice.id))!.totalDaysRead, 3);

    // --- Blog: publish, like, view, comment.
    final postId = await storage.createBlogPost(BlogPostModel(
      id: '',
      authorId: alice.id,
      authorName: 'Alice',
      title: 'Grace',
      content: 'Amazing grace',
      category: BlogCategory.values.first,
      status: BlogPostStatus.published,
      publishedAt: DateTime.now(),
      createdAt: DateTime.now(),
      likes: 500, // ignored by the server
    ));
    await storage.likeBlogPost(postId, alice.id);
    await storage.likeBlogPost(postId, alice.id); // liking twice counts once
    await storage.incrementBlogPostViews(postId);
    await storage.createBlogComment(BlogCommentModel(
      id: '',
      postId: postId,
      authorId: alice.id,
      authorName: 'Alice',
      content: 'First!',
      createdAt: DateTime.now(),
    ));
    var post = (await storage.getBlogPost(postId))!;
    expect(post.authorId, alice.id);
    expect(post.likes, 1);
    expect(post.likedBy, [alice.id]);
    expect(post.views, 1);
    expect(post.comments, 1);
    expect((await storage.getBlogPosts()).map((p) => p.id), contains(postId));
    expect((await storage.getBlogComments(postId)).single.content, 'First!');

    // Dates come back as the same moment, in local time.
    final created = post.createdAt!;
    expect(created.isUtc, isFalse);
    expect(DateTime.now().difference(created).inMinutes.abs(), lessThan(5));

    // --- Chat: the starter room exists; messages update the room.
    final general = (await storage.getGeneralChatRoom())!;
    expect(general.name, 'Gospel Discussions');
    await storage.joinChatRoom(general.id, alice.id);
    final messageId = await storage.createChatMessage(ChatMessageModel(
      id: '',
      roomId: general.id,
      senderId: alice.id,
      senderName: 'Alice',
      content: 'Peace be with you',
      type: MessageType.text,
      createdAt: DateTime.now(),
    ));
    await storage.likeChatMessage(general.id, messageId, alice.id);
    final room = (await storage.getChatRoom(general.id))!;
    expect(room.memberIds, contains(alice.id));
    expect(room.lastMessageContent, 'Peace be with you');
    expect(room.messageCount, greaterThanOrEqualTo(1));
    final messages = await storage.getChatMessages(general.id);
    expect(messages.last.content, 'Peace be with you');
    expect(messages.last.likes, 1);
    // The live stream delivers messages (via Realtime, or polling without it).
    final streamed = await storage.streamChatMessages(general.id).first
        .timeout(const Duration(seconds: 20));
    expect(streamed.map((m) => m.id), contains(messageId));

    await auth.signOut();
    expect(auth.currentUserId, isNull);

    // --- Bob signs up: he can read Alice's public things but not change them.
    final bob = await auth.signUpWithEmailAndPassword(
        email: bobEmail, password: password, displayName: 'Bob');
    final aliceSeenByBob = (await storage.getUser(alice.id))!;
    expect(aliceSeenByBob.displayName, 'Alice');
    expect(aliceSeenByBob.email, isEmpty, reason: 'emails stay private');
    expect(await storage.getFaithJourney(alice.id), isNull, reason: 'journeys are private');

    await storage.updateBlogPost(postId, {'title': 'Hacked'});
    await storage.updateUser(alice.id, {'bio': 'Hacked'});
    expect((await storage.getBlogPost(postId))!.title, 'Grace');
    expect((await storage.getUser(alice.id))!.bio, 'Hello there');
    await expectLater(
      storage.createChatMessage(ChatMessageModel(
          id: '', roomId: general.id, senderId: alice.id, senderName: 'Fake', content: 'x', type: MessageType.text)),
      completes, // stored, but always as Bob
    );
    final last = (await storage.getChatMessages(general.id)).last;
    expect(last.senderId, bob.id);

    // Following updates the other person's follower count on the server.
    await storage.followUser(alice.id);
    expect((await storage.getUser(alice.id))!.followersCount, 1);
    expect((await storage.getUser(bob.id))!.followingUserIds, [alice.id]);
    await storage.unfollowUser(alice.id);
    expect((await storage.getUser(alice.id))!.followersCount, 0);

    // Bob deletes his account; his message goes with it.
    await auth.deleteAccount();
    expect(auth.currentUserId, isNull);

    // --- Alice signs in again (wrong password first), then cleans up.
    await expectLater(
      auth.signInWithEmailAndPassword(email: aliceEmail, password: 'nope'),
      throwsA(predicate((e) => e.toString().contains('Wrong email or password'))),
    );
    final again = await auth.signInWithEmailAndPassword(email: aliceEmail, password: password);
    expect(again.id, alice.id);
    expect((await storage.getChatMessages(general.id)).any((m) => m.senderId == bob.id), isFalse);
    await storage.leaveChatRoom(general.id, alice.id);
    await auth.deleteAccount();
    expect(await storage.getGeneralChatRoom(), isNull, reason: 'signed out users see nothing');
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
}
