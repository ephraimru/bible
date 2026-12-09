import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/user_model.dart';
import 'auth_service.dart';
import 'community_service.dart';
import 'local_storage_service.dart';
import 'notification_service.dart';

final inboxServiceProvider = Provider<InboxService>((ref) {
  final service = InboxService(
    ref.read(supabaseClientProvider),
    ref.read(localStorageServiceProvider),
    ref.read(notificationServiceProvider),
  );
  ref.onDispose(service.stopPhoneAlerts);
  return service;
});

/// The signed-in member's notifications, newest first.
final inboxProvider = StreamProvider<List<InboxItem>>((ref) {
  final uid = ref.watch(authStateProvider).value?.id ?? ref.read(authServiceProvider).currentUserId;
  if (uid == null) return Stream.value(const []);
  return ref.read(inboxServiceProvider).watchInbox(uid);
});

final unreadCountProvider = Provider<int>((ref) {
  final items = ref.watch(inboxProvider).value ?? const [];
  return items.where((i) => !i.read).length;
});

/// Chat rooms the member gets notifications for.
final roomSubscriptionsProvider = StreamProvider<Set<String>>((ref) {
  final uid = ref.watch(authStateProvider).value?.id ?? ref.read(authServiceProvider).currentUserId;
  if (uid == null) return Stream.value(const {});
  return ref.read(inboxServiceProvider).watchRoomSubscriptions(uid);
});

/// One notification: a new follower, a comment on your post, or new
/// messages in a chat room you follow (grouped, with a count).
class InboxItem {
  const InboxItem({
    required this.id,
    required this.type,
    this.actorId,
    this.actorName,
    this.postId,
    this.roomId,
    this.excerpt,
    this.count = 1,
    this.read = false,
    required this.updatedAt,
  });

  final String id;
  final String type; // follow | comment | message
  final String? actorId;
  final String? actorName;
  final String? postId;
  final String? roomId;
  final String? excerpt;
  final int count;
  final bool read;
  final DateTime updatedAt;

  factory InboxItem.fromRow(Map<String, dynamic> r) => InboxItem(
        id: r['id'] as String,
        type: r['type'] as String,
        actorId: r['actor_id'] as String?,
        actorName: r['actor_name'] as String?,
        postId: r['post_id'] as String?,
        roomId: r['room_id'] as String?,
        excerpt: r['excerpt'] as String?,
        count: (r['count'] as num?)?.toInt() ?? 1,
        read: r['read'] == true,
        updatedAt: DateTime.tryParse(r['updated_at'] as String? ?? '')?.toLocal() ?? DateTime.now(),
      );

  String get _actor => actorName ?? 'Someone';
  String get _room => CommunityService.roomById(roomId ?? '')?.name ?? 'chat';

  String get title => switch (type) {
        'follow' => '$_actor started following you',
        'comment' => '$_actor commented on your post',
        'message' => count > 1 ? '$count new messages in $_room' : '$_actor in $_room',
        _ => 'Faith Mission',
      };

  String get body => switch (type) {
        'follow' => 'Tap to see their profile',
        'message' when count > 1 => '$_actor: ${excerpt ?? ''}',
        _ => excerpt ?? '',
      };

  /// The screen this notification opens.
  String get route => switch (type) {
        'follow' when actorId != null => '/member/$actorId',
        'comment' when postId != null => '/blog/post/$postId',
        'message' when roomId != null => '/chat/room/$roomId',
        _ => '/notifications',
      };

  /// The Settings switch that controls phone alerts for this type.
  String get preferenceKey => switch (type) {
        'follow' => 'notifyFollows',
        'comment' => 'notifyComments',
        _ => 'notifyMessages',
      };
}

/// Notifications (table `notifications`, created by database triggers) and
/// per-room notification settings (table `room_subscriptions`).
///
/// While the app is open or recently used, new notifications also appear as
/// phone notifications. When the app is fully closed they wait in the inbox.
class InboxService {
  InboxService(this._client, this._storage, this._phone);

  final SupabaseClient _client;
  final LocalStorageService _storage;
  final NotificationService _phone;

  StreamSubscription<List<InboxItem>>? _alertsSub;

  Stream<List<InboxItem>> watchInbox(String uid, {int limit = 50}) => _client
      .from('notifications')
      .stream(primaryKey: ['id'])
      .eq('user_id', uid)
      .order('updated_at', ascending: false)
      .limit(limit)
      .map((rows) => rows.map(InboxItem.fromRow).toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt)));

  Future<void> markRead(String id) => _client.from('notifications').update({'read': true}).eq('id', id);

  Future<void> markAllRead(String uid) =>
      _client.from('notifications').update({'read': true}).eq('user_id', uid).eq('read', false);

  Future<void> delete(String id) => _client.from('notifications').delete().eq('id', id);

  Stream<Set<String>> watchRoomSubscriptions(String uid) => _client
      .from('room_subscriptions')
      .stream(primaryKey: ['user_id', 'room_id'])
      .eq('user_id', uid)
      .map((rows) => rows.map((r) => r['room_id'] as String).toSet());

  Future<void> setRoomSubscribed(String uid, String roomId, bool on) async {
    if (on) {
      await _client
          .from('room_subscriptions')
          .upsert({'user_id': uid, 'room_id': roomId}, ignoreDuplicates: true);
    } else {
      await _client.from('room_subscriptions').delete().match({'user_id': uid, 'room_id': roomId});
    }
  }

  // ------------------------------------------------------- phone alerts

  static String _lastShownKey(String uid) => 'inbox_last_alert_$uid';

  /// Shows a phone notification for each new unread notification (respecting
  /// the member's Settings), including ones that arrived while the app was
  /// closed.
  void startPhoneAlerts(String uid) {
    stopPhoneAlerts();
    _alertsSub = watchInbox(uid).listen((items) async {
      final user = await _storage.getUser(uid);
      final lastShownMs = _storage.getAppSetting<int>(_lastShownKey(uid)) ?? 0;
      var newest = lastShownMs;
      for (final item in items.reversed) {
        final at = item.updatedAt.millisecondsSinceEpoch;
        if (item.read || at <= lastShownMs) continue;
        if (at > newest) newest = at;
        if (user != null && !user.boolPref(item.preferenceKey)) continue;
        if (user != null && item.actorId != null && user.blockedUserIds.contains(item.actorId)) continue;
        try {
          await _phone.showNotification(
            id: item.id.hashCode & 0x7fffffff,
            title: item.title,
            body: item.body,
            data: {'type': 'inbox', 'route': item.route},
          );
        } catch (e) {
          debugPrint('Could not show notification: $e');
        }
      }
      if (newest > lastShownMs) await _storage.setAppSetting(_lastShownKey(uid), newest);
    }, onError: (Object e) => debugPrint('Inbox error: $e'));
  }

  void stopPhoneAlerts() {
    _alertsSub?.cancel();
    _alertsSub = null;
  }
}

extension InboxPreferences on UserModel {
  bool get notifyFollows => boolPref('notifyFollows');
  bool get notifyComments => boolPref('notifyComments');
  bool get notifyMessages => boolPref('notifyMessages');
}
