import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/blog_model.dart';
import '../models/chat_model.dart';
import '../models/user_model.dart';
import 'auth_service.dart';

final communityServiceProvider = Provider<CommunityService>((ref) {
  return CommunityService(ref.read(supabaseClientProvider));
});

/// The shared, online parts of the app: the blog and the chat rooms.
///
/// Tables (see supabase/migrations): `posts`, `post_likes`, `comments`,
/// `messages`, `reports`. Counters and notifications are maintained by the
/// database; access is limited by row-level security.
class CommunityService {
  CommunityService(this._client);

  final SupabaseClient _client;

  static const int maxMessageLength = 1000;
  static const int maxCommentLength = 1000;

  /// The chat rooms. They are fixed, so nobody has to create them.
  static final List<ChatRoomModel> rooms = [
    const ChatRoomModel(
      id: 'general',
      name: 'Gospel Discussions',
      type: ChatRoomType.general,
      description: 'Talk about the Gospel and what God is doing in your life.',
    ),
    const ChatRoomModel(
      id: 'prayer',
      name: 'Prayer Requests',
      type: ChatRoomType.prayerGroup,
      description: 'Share prayer requests and pray for one another.',
    ),
    const ChatRoomModel(
      id: 'bible-study',
      name: 'Bible Study',
      type: ChatRoomType.bibleStudy,
      description: 'Questions and insights from your reading.',
    ),
    const ChatRoomModel(
      id: 'testimonies',
      name: 'Testimonies',
      type: ChatRoomType.testimonies,
      description: 'Tell how God has worked in your life.',
    ),
  ];

  static ChatRoomModel? roomById(String id) {
    for (final room in rooms) {
      if (room.id == id) return room;
    }
    return null;
  }

  // ------------------------------------------------------------ mapping

  static DateTime? _date(dynamic v) => v == null ? null : DateTime.tryParse(v as String)?.toLocal();

  static BlogPostModel? _post(Map<String, dynamic> r, {List<String> likedBy = const []}) {
    final category = BlogCategory.values.asNameMap()[r['category']];
    if (category == null) return null;
    return BlogPostModel(
      id: r['id'] as String,
      title: r['title'] as String,
      content: r['content'] as String,
      excerpt: r['excerpt'] as String?,
      authorId: r['author_id'] as String,
      authorName: r['author_name'] as String?,
      category: category,
      status: BlogPostStatus.values.asNameMap()[r['status']] ?? BlogPostStatus.published,
      tags: List<String>.from(r['tags'] as List? ?? const []),
      likes: (r['likes_count'] as num?)?.toInt() ?? 0,
      comments: (r['comments_count'] as num?)?.toInt() ?? 0,
      views: (r['views'] as num?)?.toInt() ?? 0,
      readingTime: (r['reading_time'] as num?)?.toInt() ?? 1,
      likedBy: likedBy,
      publishedAt: _date(r['published_at']),
      createdAt: _date(r['created_at']),
      updatedAt: _date(r['updated_at']),
    );
  }

  static BlogCommentModel _comment(Map<String, dynamic> r) => BlogCommentModel(
        id: r['id'] as String,
        postId: r['post_id'] as String,
        authorId: r['author_id'] as String,
        authorName: r['author_name'] as String?,
        content: r['content'] as String,
        createdAt: _date(r['created_at']),
      );

  static ChatMessageModel _message(Map<String, dynamic> r) => ChatMessageModel(
        id: r['id'] as String,
        roomId: r['room_id'] as String,
        senderId: r['sender_id'] as String,
        senderName: r['sender_name'] as String?,
        type: MessageType.text,
        content: r['content'] as String,
        moderationStatus: r['moderation_status'] == 'flagged' ? ModerationStatus.flagged : ModerationStatus.approved,
        requiresReview: r['requires_review'] == true,
        createdAt: _date(r['created_at']),
      );

  static String _displayName(UserModel user) =>
      user.chosenTitle != null ? '${user.chosenTitle} ${user.displayName}' : user.displayName;

  List<BlogPostModel> _publishedPosts(List<Map<String, dynamic>> rows) => rows
      .map((r) => _post(r))
      .whereType<BlogPostModel>()
      .where((p) => p.status == BlogPostStatus.published)
      .toList()
    ..sort((a, b) => (b.publishedAt ?? DateTime.now()).compareTo(a.publishedAt ?? DateTime.now()));

  // --------------------------------------------------------------- blog

  /// Newest published posts first, updated live.
  Stream<List<BlogPostModel>> watchPosts({int limit = 50}) => _client
      .from('posts')
      .stream(primaryKey: ['id'])
      .order('published_at', ascending: false)
      .limit(limit)
      .map(_publishedPosts);

  /// One member's posts, newest first.
  Stream<List<BlogPostModel>> watchPostsBy(String authorId, {int limit = 50}) => _client
      .from('posts')
      .stream(primaryKey: ['id'])
      .eq('author_id', authorId)
      .order('published_at', ascending: false)
      .limit(limit)
      .map(_publishedPosts);

  /// A post with the ids of the members who liked it, updated live.
  Stream<BlogPostModel?> watchPost(String postId) {
    final posts = _client.from('posts').stream(primaryKey: ['id']).eq('id', postId);
    final likes = _client
        .from('post_likes')
        .stream(primaryKey: ['post_id', 'user_id'])
        .eq('post_id', postId)
        .map((rows) => rows.map((r) => r['user_id'] as String).toList());
    return _combine(posts, likes, (rows, likedBy) => rows.isEmpty ? null : _post(rows.first, likedBy: likedBy));
  }

  /// Publishes a post by [author]. The database only accepts it from Bishops.
  Future<String> createPost({
    required UserModel author,
    required String title,
    required String content,
    required BlogCategory category,
    String? excerpt,
    List<String> tags = const [],
  }) async {
    final words = content.trim().split(RegExp(r'\s+')).length;
    final row = await _client
        .from('posts')
        .insert({
          'author_id': author.id,
          'author_name': _displayName(author),
          'title': title.trim(),
          'content': content.trim(),
          'excerpt': (excerpt == null || excerpt.trim().isEmpty) ? null : excerpt.trim(),
          'category': category.name,
          'tags': tags,
          'reading_time': (words / 200).ceil().clamp(1, 120),
        })
        .select('id')
        .single();
    return row['id'] as String;
  }

  Future<void> deletePost(String postId) => _client.from('posts').delete().eq('id', postId);

  Future<void> setPostLiked(String postId, String userId, bool liked) async {
    if (liked) {
      await _client
          .from('post_likes')
          .upsert({'post_id': postId, 'user_id': userId}, ignoreDuplicates: true);
    } else {
      await _client.from('post_likes').delete().match({'post_id': postId, 'user_id': userId});
    }
  }

  Future<void> recordView(String postId) =>
      _client.rpc('record_post_view', params: {'p_post_id': postId});

  /// Comments on a post, oldest first, updated live.
  Stream<List<BlogCommentModel>> watchComments(String postId) => _client
      .from('comments')
      .stream(primaryKey: ['id'])
      .eq('post_id', postId)
      .order('created_at')
      .limit(500)
      .map((rows) => rows.map(_comment).toList()
        ..sort((a, b) => (a.createdAt ?? DateTime.now()).compareTo(b.createdAt ?? DateTime.now())));

  Future<void> addComment({
    required String postId,
    required UserModel author,
    required String content,
  }) =>
      _client.from('comments').insert({
        'post_id': postId,
        'author_id': author.id,
        'author_name': _displayName(author),
        'content': content.trim(),
      });

  Future<void> deleteComment(String postId, String commentId) =>
      _client.from('comments').delete().eq('id', commentId);

  // --------------------------------------------------------------- chat

  /// The latest [limit] messages in a room, oldest first, updated live.
  Stream<List<ChatMessageModel>> watchMessages(String roomId, {int limit = 100}) => _client
      .from('messages')
      .stream(primaryKey: ['id'])
      .eq('room_id', roomId)
      .order('created_at', ascending: false)
      .limit(limit)
      .map((rows) => rows.map(_message).toList()
        ..sort((a, b) => (a.createdAt ?? DateTime.now()).compareTo(b.createdAt ?? DateTime.now())));

  Stream<ChatMessageModel?> watchLastMessage(String roomId) =>
      watchMessages(roomId, limit: 1).map((m) => m.isEmpty ? null : m.last);

  Future<void> sendMessage({
    required String roomId,
    required UserModel sender,
    required String content,
    bool flagged = false,
  }) =>
      _client.from('messages').insert({
        'room_id': roomId,
        'sender_id': sender.id,
        'sender_name': _displayName(sender),
        'content': content.trim(),
        'moderation_status': flagged ? 'flagged' : 'approved',
        'requires_review': flagged,
      });

  Future<void> deleteMessage(String roomId, String messageId) =>
      _client.from('messages').delete().eq('id', messageId);

  // ------------------------------------------------------------ reports

  /// Files a report for the admin to review in the Supabase dashboard.
  Future<void> report({
    required String reporterId,
    required String contentPath,
    required String reason,
    String? authorId,
    String? excerpt,
  }) =>
      _client.from('reports').insert({
        'reporter_id': reporterId,
        'content_path': contentPath,
        'author_id': authorId,
        'reason': reason,
        'excerpt': excerpt == null || excerpt.length <= 300 ? excerpt : '${excerpt.substring(0, 300)}…',
      });

  /// Where a reported item lives (table and id), shown to the admin.
  static String postPath(String postId) => 'posts/$postId';
  static String commentPath(String postId, String commentId) => 'comments/$commentId';
  static String messagePath(String roomId, String messageId) => 'messages/$messageId';

  // ------------------------------------------------------------ helpers

  /// Emits [combine] of the latest values of [a] and [b] once both have one.
  static Stream<R> _combine<A, B, R>(Stream<A> a, Stream<B> b, R Function(A, B) combine) {
    late StreamController<R> controller;
    StreamSubscription<A>? subA;
    StreamSubscription<B>? subB;
    A? lastA;
    B? lastB;
    var hasA = false, hasB = false;
    void emit() {
      if (hasA && hasB) controller.add(combine(lastA as A, lastB as B));
    }

    controller = StreamController<R>(
      onListen: () {
        subA = a.listen((v) {
          lastA = v;
          hasA = true;
          emit();
        }, onError: controller.addError);
        subB = b.listen((v) {
          lastB = v;
          hasB = true;
          emit();
        }, onError: controller.addError);
      },
      onCancel: () async {
        await subA?.cancel();
        await subB?.cancel();
      },
    );
    return controller.stream;
  }
}
