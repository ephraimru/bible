import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/blog_model.dart';
import '../models/chat_model.dart';
import '../models/faith_journey_model.dart';
import '../models/premium_model.dart';
import '../models/user_model.dart';
import '../models/verse_model.dart';
import 'remote_table.dart';

// On-device (Hive) box names
const String kVersesBox = 'verses';
const String kDailyVersesBox = 'daily_verses';
const String kAppSettingsBox = 'app_settings';

// Storage service provider
final storageServiceProvider = Provider<StorageService>((ref) {
  return StorageService();
});

/// Converts a value into something `jsonEncode` accepts, so that partial
/// updates (which may contain enums, dates or models) can be merged into a
/// model's stored JSON.
Object? toJsonValue(Object? value) {
  if (value == null || value is String || value is num || value is bool) {
    return value;
  }
  if (value is DateTime) return value.toIso8601String();
  if (value is Duration) return value.inMicroseconds;
  if (value is Enum) return value.name;
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), toJsonValue(v)));
  }
  if (value is Iterable) return value.map(toJsonValue).toList();
  return toJsonValue((value as dynamic).toJson());
}

/// Newest-first comparison for nullable dates (nulls sort last).
int compareNewestFirst(DateTime? a, DateTime? b) {
  if (a == null && b == null) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  return b.compareTo(a);
}

/// A Hive box that stores models as JSON strings, so no Hive type adapters
/// are needed for the freezed models.
class JsonBox<T> {
  JsonBox(this.name, this._fromJson, this._toJson);

  final String name;
  final T Function(Map<String, dynamic> json) _fromJson;
  final Map<String, dynamic> Function(T value) _toJson;

  Box<String> get _box => Hive.box<String>(name);

  Future<void> open() => Hive.openBox<String>(name);

  T? _decode(String? raw) =>
      raw == null ? null : _fromJson(jsonDecode(raw) as Map<String, dynamic>);

  T? get(String key) => _decode(_box.get(key));

  Iterable<T> get values => _box.values.map((raw) => _decode(raw) as T);

  Future<void> put(String key, T value) =>
      _box.put(key, jsonEncode(_toJson(value)));

  Future<void> delete(String key) => _box.delete(key);

  Future<void> clear() => _box.clear();

  /// Merges [updates] (field name -> new value) into the stored model.
  /// Returns the updated model, or null if [key] does not exist.
  Future<T?> update(String key, Map<String, dynamic> updates) async {
    final raw = _box.get(key);
    if (raw == null) return null;
    final merged = jsonDecode(raw) as Map<String, dynamic>
      ..addAll(toJsonValue(updates) as Map<String, dynamic>);
    final value = _fromJson(merged);
    await put(key, value);
    return value;
  }

  /// Emits the current value of [key], then every later change to it.
  Stream<T?> watchKey(String key) async* {
    yield get(key);
    yield* _box
        .watch(key: key)
        .map((event) => event.deleted ? null : _decode(event.value as String?));
  }

  /// Emits whenever anything in the box changes.
  Stream<void> watchAll() => _box.watch().map((_) {});
}

/// The app's data. Shared and personal data (profiles, blog, chat, faith
/// journey, subscriptions) lives in Supabase; the Bible text, daily verses
/// and app settings stay on the device.
class StorageService {
  static const Uuid _uuid = Uuid();

  // On the device.
  final _verses = JsonBox<VerseModel>(
      kVersesBox, VerseModel.fromJson, (v) => v.toJson());
  final _dailyVerses = JsonBox<DailyVerseModel>(
      kDailyVersesBox, DailyVerseModel.fromJson, (v) => v.toJson());

  // In Supabase.
  final _users = RemoteTable<UserModel>(
    'profiles',
    UserModel.fromJson,
    (v) => v.toJson(),
    // Email addresses are private: the server never stores them in
    // profiles, so the signed-in user's comes from their session.
    fixRow: (data) {
      final me = Supabase.instance.client.auth.currentUser;
      return {
        ...data,
        'email': data['id'] == me?.id ? (me?.email ?? '') : '',
        'displayName': data['displayName'] ?? '',
      };
    },
  );
  final _blogPosts = RemoteTable<BlogPostModel>(
      'blog_posts', BlogPostModel.fromJson, (v) => v.toJson());
  final _blogComments = RemoteTable<BlogCommentModel>(
      'blog_comments', BlogCommentModel.fromJson, (v) => v.toJson(),
      columns: (c) => {'post_id': c.postId});
  final _chatRooms = RemoteTable<ChatRoomModel>(
      'chat_rooms', ChatRoomModel.fromJson, (v) => v.toJson());
  final _chatMessages = RemoteTable<ChatMessageModel>(
      'chat_messages', ChatMessageModel.fromJson, (v) => v.toJson(),
      columns: (m) => {'room_id': m.roomId});
  final _faithJourneys = RemoteTable<FaithJourney>(
      'faith_journeys', FaithJourney.fromJson, (v) => v.toJson(),
      keyColumn: 'user_id');
  final _readingHabits = RemoteTable<ReadingHabit>(
      'reading_habits', ReadingHabit.fromJson, (v) => v.toJson(),
      keyColumn: 'user_id');
  final _readingSessions = RemoteTable<ReadingSession>(
      'reading_sessions', ReadingSession.fromJson, (v) => v.toJson());
  final _subscriptions = RemoteTable<Subscription>(
      'subscriptions', Subscription.fromJson, (v) => v.toJson());
  final _payments = RemoteTable<Payment>(
      'payments', Payment.fromJson, (v) => v.toJson());
  final _moderationReports = RemoteTable<ModerationReportModel>(
      'moderation_reports', ModerationReportModel.fromJson, (v) => v.toJson());

  SupabaseClient get _client => Supabase.instance.client;

  String? get _myId => _client.auth.currentUser?.id;

  Future<void> _rpc(String function, Map<String, dynamic> params) async {
    await _client.rpc(function, params: params);
  }

  // Open the on-device storage.
  Future<void> initialize() async {
    await Hive.initFlutter();
    await _verses.open();
    await _dailyVerses.open();
    await Hive.openBox(kAppSettingsBox);
  }

  // Generate unique ID
  String generateId() => _uuid.v4();

  String _idOrNew(String id) => id.isEmpty ? generateId() : id;

  Future<void> close() async {
    await Hive.close();
  }

  // ============ USER OPERATIONS ============

  /// Profiles are created by the server when someone signs up; this only
  /// fills in the signed-in user's own profile.
  Future<void> createUser(UserModel user) => _users.put(user.id, user);

  Future<UserModel?> getUser(String userId) => _users.get(userId);

  /// [updates] maps UserModel field names to new values. Only the signed-in
  /// user's own profile can be changed.
  Future<void> updateUser(String userId, Map<String, dynamic> updates) async {
    await _users.update(
        userId, toJsonValue({'updatedAt': DateTime.now(), ...updates}) as Map<String, dynamic>);
  }

  /// Deletes the signed-in user's account and all of their data.
  Future<void> deleteUser(String userId) async {
    if (userId != _myId) return;
    await _rpc('delete_my_account', {});
  }

  Future<List<UserModel>> getAllUsers() => _users.all();

  Future<List<UserModel>> searchUsers({String? query, int limit = 20}) async {
    var request = _users.table.select();
    if (query != null && query.isNotEmpty) {
      final q = query.replaceAll(RegExp(r'[%_,()]'), ' ');
      request = request.ilike('data->>displayName', '%$q%');
    }
    return _users.decodeAll(await request.limit(limit));
  }

  Future<void> followUser(String targetUserId) =>
      _rpc('set_following', {'p_target': targetUserId, 'p_follow': true});

  Future<void> unfollowUser(String targetUserId) =>
      _rpc('set_following', {'p_target': targetUserId, 'p_follow': false});

  Future<void> addSavedVerse(String userId, String verseId) async {
    final user = await getUser(userId);
    if (user == null) return;
    final ids = {...user.savedVerseIds, verseId}.toList();
    await updateUser(userId, {'savedVerseIds': ids, 'savedVersesCount': ids.length});
  }

  Future<void> removeSavedVerse(String userId, String verseId) async {
    final user = await getUser(userId);
    if (user == null) return;
    final ids = user.savedVerseIds.where((id) => id != verseId).toList();
    await updateUser(userId, {'savedVerseIds': ids, 'savedVersesCount': ids.length});
  }

  Future<void> addLikedVerse(String userId, String verseId) async {
    final user = await getUser(userId);
    if (user == null) return;
    final ids = {...user.likedVerseIds, verseId}.toList();
    await updateUser(userId, {'likedVerseIds': ids, 'likedVersesCount': ids.length});
  }

  Future<void> removeLikedVerse(String userId, String verseId) async {
    final user = await getUser(userId);
    if (user == null) return;
    final ids = user.likedVerseIds.where((id) => id != verseId).toList();
    await updateUser(userId, {'likedVerseIds': ids, 'likedVersesCount': ids.length});
  }

  Stream<UserModel?> streamUser(String userId) => _users.watchKey(userId);

  // ============ VERSE OPERATIONS (on the device) ============

  Future<void> createVerse(VerseModel verse) => _verses.put(verse.id, verse);

  Future<VerseModel?> getVerse(String verseId) async => _verses.get(verseId);

  Future<void> updateVerse(String verseId, Map<String, dynamic> updates) async {
    await _verses.update(verseId, updates);
  }

  Future<List<VerseModel>> getAllVerses() async => _verses.values.toList();

  Future<List<VerseModel>> getVersesByBook(String book) async =>
      _verses.values.where((verse) => verse.book == book).toList();

  Future<List<VerseModel>> getVersesByChapter(String book, int chapter) async =>
      _verses.values
          .where((verse) => verse.book == book && verse.chapter == chapter)
          .sortedBy<num>((verse) => verse.verse);

  Future<List<VerseModel>> searchVerses({
    String? query,
    String? book,
    int? chapter,
    int limit = 50,
  }) async {
    Iterable<VerseModel> verses = _verses.values;
    if (book != null) verses = verses.where((v) => v.book == book);
    if (chapter != null) verses = verses.where((v) => v.chapter == chapter);
    if (query != null && query.isNotEmpty) {
      final q = query.toLowerCase();
      verses = verses.where((v) =>
          v.text.toLowerCase().contains(q) ||
          v.reference.toLowerCase().contains(q));
    }
    return verses.take(limit).toList();
  }

  Future<VerseModel?> getRandomVerse() async {
    final verses = _verses.values.toList();
    if (verses.isEmpty) return null;
    final randomIndex = DateTime.now().millisecondsSinceEpoch % verses.length;
    return verses[randomIndex];
  }

  Future<void> likeVerse(String verseId, String userId) async {
    final verse = _verses.get(verseId);
    if (verse == null) return;
    final likedBy = {...verse.likedBy, userId}.toList();
    await updateVerse(verseId, {'likes': likedBy.length, 'likedBy': likedBy});
  }

  Future<void> unlikeVerse(String verseId, String userId) async {
    final verse = _verses.get(verseId);
    if (verse == null) return;
    final likedBy = verse.likedBy.where((id) => id != userId).toList();
    await updateVerse(verseId, {'likes': likedBy.length, 'likedBy': likedBy});
  }

  Future<void> saveVerse(String verseId, String userId) async {
    final verse = _verses.get(verseId);
    if (verse == null) return;
    final savedBy = {...verse.savedBy, userId}.toList();
    await updateVerse(verseId, {'saves': savedBy.length, 'savedBy': savedBy});
  }

  Future<void> unsaveVerse(String verseId, String userId) async {
    final verse = _verses.get(verseId);
    if (verse == null) return;
    final savedBy = verse.savedBy.where((id) => id != userId).toList();
    await updateVerse(verseId, {'saves': savedBy.length, 'savedBy': savedBy});
  }

  Future<void> deleteVerse(String verseId) => _verses.delete(verseId);

  // ============ DAILY VERSE OPERATIONS (on the device) ============

  String _dateKey(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  Future<void> createDailyVerse(DailyVerseModel dailyVerse) =>
      _dailyVerses.put(_dateKey(dailyVerse.date), dailyVerse);

  Future<DailyVerseModel?> getDailyVerse(DateTime date) async =>
      _dailyVerses.get(_dateKey(date));

  // ============ BLOG OPERATIONS ============

  /// Stores [post] and returns its ID (a new one if `post.id` is empty).
  Future<String> createBlogPost(BlogPostModel post) async {
    final id = _idOrNew(post.id);
    await _blogPosts.put(id, post.copyWith(id: id));
    return id;
  }

  Future<BlogPostModel?> getBlogPost(String postId) => _blogPosts.get(postId);

  Future<void> updateBlogPost(String postId, Map<String, dynamic> updates) async {
    await _blogPosts.update(postId,
        toJsonValue({'updatedAt': DateTime.now(), ...updates}) as Map<String, dynamic>);
  }

  /// Deletes the post; its comments go with it.
  Future<void> deleteBlogPost(String postId) => _blogPosts.delete(postId);

  Future<List<BlogPostModel>> getBlogPosts({
    int limit = 20,
    BlogCategory? category,
    String? authorId,
    bool featuredOnly = false,
  }) async {
    var request = _blogPosts.table.select().eq('data->>status', BlogPostStatus.published.name);
    if (category != null) request = request.eq('data->>category', category.name);
    if (authorId != null) request = request.eq('author_id', authorId);
    if (featuredOnly) request = request.eq('data->>isFeatured', 'true');
    final rows = await request.order('created_at').limit(limit);
    return _blogPosts
        .decodeAll(rows)
        .sorted((a, b) => compareNewestFirst(a.publishedAt ?? a.createdAt, b.publishedAt ?? b.createdAt));
  }

  /// Every post the signed-in user can see (published ones and their own).
  Future<List<BlogPostModel>> getAllBlogPosts() async =>
      _blogPosts.decodeAll(await _blogPosts.table.select().order('created_at').limit(500));

  Future<List<BlogPostModel>> getFeaturedBlogPosts(int limit) =>
      getBlogPosts(limit: limit, featuredOnly: true);

  Future<List<BlogPostModel>> getPopularBlogPosts(int limit) async =>
      (await getBlogPosts(limit: 200)).sorted((a, b) => b.views.compareTo(a.views)).take(limit).toList();

  Future<List<BlogPostModel>> getUserBlogPosts(String userId, int limit) =>
      getBlogPosts(limit: limit, authorId: userId);

  Future<void> incrementBlogPostViews(String postId) =>
      _rpc('increment_post_views', {'p_post_id': postId});

  Future<void> likeBlogPost(String postId, String userId) => _rpc(
      'set_post_reaction', {'p_post_id': postId, 'p_field': 'likedBy', 'p_on': true});

  Future<void> unlikeBlogPost(String postId, String userId) => _rpc(
      'set_post_reaction', {'p_post_id': postId, 'p_field': 'likedBy', 'p_on': false});

  Future<void> bookmarkBlogPost(String postId, String userId) async {
    await _rpc('set_post_reaction',
        {'p_post_id': postId, 'p_field': 'bookmarkedBy', 'p_on': true});
    final user = await getUser(userId);
    if (user != null) {
      await updateUser(userId, {
        'bookmarkedBlogPostIds': {...user.bookmarkedBlogPostIds, postId}.toList(),
      });
    }
  }

  Future<void> removeBookmarkBlogPost(String postId, String userId) async {
    await _rpc('set_post_reaction',
        {'p_post_id': postId, 'p_field': 'bookmarkedBy', 'p_on': false});
    final user = await getUser(userId);
    if (user != null) {
      await updateUser(userId, {
        'bookmarkedBlogPostIds':
            user.bookmarkedBlogPostIds.where((id) => id != postId).toList(),
      });
    }
  }

  // ============ BLOG COMMENT OPERATIONS ============

  /// Stores [comment] and returns its ID. The server keeps the post's
  /// comment count up to date.
  Future<String> createBlogComment(BlogCommentModel comment) async {
    final id = _idOrNew(comment.id);
    await _blogComments.put(
      id,
      comment.copyWith(id: id, createdAt: comment.createdAt ?? DateTime.now()),
    );
    return id;
  }

  /// Comments for [postId], oldest first.
  Future<List<BlogCommentModel>> getBlogComments(String postId) async {
    final rows = await _blogComments.table
        .select()
        .eq('post_id', postId)
        .order('created_at', ascending: true)
        .limit(500);
    return _blogComments.decodeAll(rows).where((c) => !c.isDeleted).toList();
  }

  Future<void> likeBlogComment(String postId, String commentId, String userId) =>
      _rpc('set_comment_like', {'p_comment_id': commentId, 'p_on': true});

  Future<void> unlikeBlogComment(String postId, String commentId, String userId) =>
      _rpc('set_comment_like', {'p_comment_id': commentId, 'p_on': false});

  // ============ CHAT OPERATIONS ============

  /// Stores [room] and returns its ID (a new one if `room.id` is empty).
  Future<String> createChatRoom(ChatRoomModel room) async {
    final id = _idOrNew(room.id);
    await _chatRooms.put(id, room.copyWith(id: id));
    return id;
  }

  Future<ChatRoomModel?> getChatRoom(String roomId) => _chatRooms.get(roomId);

  Future<List<ChatRoomModel>> getChatRooms({ChatRoomType? type, int limit = 50}) async {
    var rooms = (await _chatRooms.all()).where((room) => !room.isArchived);
    if (type != null) rooms = rooms.where((room) => room.type == type);
    return rooms
        .sorted((a, b) => compareNewestFirst(a.lastMessageAt, b.lastMessageAt))
        .take(limit)
        .toList();
  }

  Future<List<ChatRoomModel>> getAllChatRooms() => _chatRooms.all();

  /// The shared "Gospel Discussions" room created by supabase/setup.sql.
  Future<ChatRoomModel?> getGeneralChatRoom() async =>
      await _chatRooms.get('general') ??
      (await _chatRooms.all()).firstWhereOrNull(
          (room) => room.type == ChatRoomType.general && room.name == 'Gospel Discussions');

  /// Stores [message] and returns its ID. The server updates the room's
  /// last-message details.
  Future<String> createChatMessage(ChatMessageModel message) async {
    final id = _idOrNew(message.id);
    await _chatMessages.put(
      id,
      message.copyWith(id: id, createdAt: message.createdAt ?? DateTime.now()),
    );
    return id;
  }

  /// The latest messages in [roomId], oldest first; emits again on every
  /// new, changed or deleted message.
  Stream<List<ChatMessageModel>> streamChatMessages(String roomId, {int limit = 200}) =>
      liveWithFallback(
        _chatMessages.table
            .stream(primaryKey: ['id'])
            .eq('room_id', roomId)
            .order('created_at', ascending: false)
            .limit(limit)
            .map((rows) => _chatMessages.decodeAll(rows).reversed.toList()),
        () => getChatMessages(roomId, limit: limit),
        every: const Duration(seconds: 3),
      );

  /// The most recent [limit] messages in [roomId], oldest first.
  Future<List<ChatMessageModel>> getChatMessages(String roomId, {int limit = 50}) async {
    final rows = await _chatMessages.table
        .select()
        .eq('room_id', roomId)
        .order('created_at', ascending: false)
        .limit(limit);
    return _chatMessages.decodeAll(rows).reversed.toList();
  }

  Future<List<ChatMessageModel>> getRecentChatMessages(String roomId, {int limit = 50}) =>
      getChatMessages(roomId, limit: limit);

  Future<void> updateChatMessage(
      String roomId, String messageId, Map<String, dynamic> updates) async {
    await _chatMessages.update(messageId,
        toJsonValue({'updatedAt': DateTime.now(), ...updates}) as Map<String, dynamic>);
  }

  Future<void> likeChatMessage(String roomId, String messageId, String userId) =>
      _rpc('set_message_like', {'p_message_id': messageId, 'p_on': true});

  Future<void> unlikeChatMessage(String roomId, String messageId, String userId) =>
      _rpc('set_message_like', {'p_message_id': messageId, 'p_on': false});

  Future<void> joinChatRoom(String roomId, String userId) =>
      _rpc('set_room_membership', {'p_room_id': roomId, 'p_join': true});

  Future<void> leaveChatRoom(String roomId, String userId) =>
      _rpc('set_room_membership', {'p_room_id': roomId, 'p_join': false});

  Future<void> updateChatRoom(String roomId, Map<String, dynamic> updates) async {
    await _chatRooms.update(roomId,
        toJsonValue({'updatedAt': DateTime.now(), ...updates}) as Map<String, dynamic>);
  }

  /// Deletes the room; its messages go with it.
  Future<void> deleteChatRoom(String roomId) => _chatRooms.delete(roomId);

  // ============ FAITH JOURNEY OPERATIONS ============

  Future<void> createFaithJourney(FaithJourney journey) =>
      _faithJourneys.put(journey.userId, journey);

  Future<FaithJourney?> getFaithJourney(String userId) => _faithJourneys.get(userId);

  Future<void> updateFaithJourney(String userId, Map<String, dynamic> updates) async {
    await _faithJourneys.update(userId,
        toJsonValue({'lastUpdatedAt': DateTime.now(), ...updates}) as Map<String, dynamic>);
  }

  Future<void> deleteFaithJourney(String userId) => _faithJourneys.delete(userId);

  Stream<FaithJourney?> streamFaithJourney(String userId) => _faithJourneys.watchKey(userId);

  // ============ READING HABIT OPERATIONS ============

  Future<ReadingHabit?> getReadingHabit(String userId) => _readingHabits.get(userId);

  Future<void> updateReadingHabit(String userId, Map<String, dynamic> updates) async {
    await _readingHabits.update(userId, toJsonValue(updates) as Map<String, dynamic>);
  }

  Future<void> createReadingHabit(ReadingHabit habit) =>
      _readingHabits.put(habit.userId, habit);

  Future<void> deleteReadingHabit(String userId) => _readingHabits.delete(userId);

  Stream<ReadingHabit?> streamReadingHabit(String userId) => _readingHabits.watchKey(userId);

  Future<void> recordReadingSession(ReadingSession session) =>
      _readingSessions.put(_idOrNew(session.id), session);

  Future<List<ReadingSession>> getReadingSessions(String userId) async {
    final rows = await _readingSessions.table
        .select()
        .eq('user_id', userId)
        .order('created_at', ascending: false)
        .limit(500);
    return _readingSessions
        .decodeAll(rows)
        .sorted((a, b) => b.startedAt.compareTo(a.startedAt));
  }

  // ============ SUBSCRIPTION OPERATIONS ============

  /// Stores [subscription] and returns its ID (a new one if its ID is empty).
  Future<String> createSubscription(Subscription subscription) async {
    final id = _idOrNew(subscription.id);
    await _subscriptions.put(id, subscription.copyWith(id: id));
    return id;
  }

  /// The active subscription for [userId] that ends last, if any.
  Future<Subscription?> getActiveSubscription(String userId) async =>
      (await getUserSubscriptions(userId))
          .where((sub) => sub.isActive)
          .sorted((a, b) => b.endDate.compareTo(a.endDate))
          .firstOrNull;

  Future<List<Subscription>> getUserSubscriptions(String userId) async {
    final rows = await _subscriptions.table.select().eq('user_id', userId).limit(200);
    return _subscriptions
        .decodeAll(rows)
        .sorted((a, b) => b.startDate.compareTo(a.startDate));
  }

  Future<Subscription?> getSubscription(String subscriptionId) =>
      _subscriptions.get(subscriptionId);

  Future<void> updateSubscription(String subscriptionId, Map<String, dynamic> updates) async {
    await _subscriptions.update(subscriptionId,
        toJsonValue({'updatedAt': DateTime.now(), ...updates}) as Map<String, dynamic>);
  }

  Future<void> deleteSubscription(String subscriptionId) =>
      _subscriptions.delete(subscriptionId);

  // ============ PAYMENT OPERATIONS ============

  /// Stores [payment] and returns its ID (a new one if its ID is empty).
  Future<String> createPayment(Payment payment) async {
    final id = _idOrNew(payment.id);
    await _payments.put(id, payment.copyWith(id: id));
    return id;
  }

  Future<Payment?> getPayment(String paymentId) => _payments.get(paymentId);

  Future<List<Payment>> getUserPayments(String userId) async {
    final rows = await _payments.table.select().eq('user_id', userId).limit(200);
    return _payments
        .decodeAll(rows)
        .sorted((a, b) => compareNewestFirst(a.createdAt, b.createdAt));
  }

  Future<void> updatePayment(String paymentId, Map<String, dynamic> updates) async {
    await _payments.update(paymentId, toJsonValue(updates) as Map<String, dynamic>);
  }

  Future<void> deletePayment(String paymentId) => _payments.delete(paymentId);

  // ============ APP SETTINGS (on the device) ============

  Box get _appSettingsBox => Hive.box(kAppSettingsBox);

  T? getAppSetting<T>(String key) => _appSettingsBox.get(key) as T?;

  Future<void> setAppSetting(String key, dynamic value) async {
    await _appSettingsBox.put(key, value);
  }

  // ============ MODERATION OPERATIONS ============

  /// Files a report. Reports are reviewed in the Supabase dashboard.
  Future<void> createModerationReport(ModerationReportModel report) =>
      _moderationReports.put(_idOrNew(report.id), report);

  Future<ModerationReportModel?> getModerationReport(String reportId) =>
      _moderationReports.get(reportId);

  /// The signed-in user's own reports.
  Future<List<ModerationReportModel>> getModerationReports({
    ModerationStatus? status,
    int limit = 50,
  }) async {
    var reports = (await _moderationReports.all(limit: 500)).where((_) => true);
    if (status != null) reports = reports.where((r) => r.status == status);
    return reports.take(limit).toList();
  }

  Future<void> updateModerationReport(String reportId, Map<String, dynamic> updates) async {
    await _moderationReports.update(reportId, toJsonValue(updates) as Map<String, dynamic>);
  }

  Future<void> deleteModerationReport(String reportId) =>
      _moderationReports.delete(reportId);

  // ============ BATCH OPERATIONS ============

  Future<void> batchWrite(List<Future<void> Function()> operations) async {
    for (final operation in operations) {
      await operation();
    }
  }
}
