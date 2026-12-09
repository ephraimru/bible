import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../config/theme.dart';
import '../../services/auth_service.dart';
import '../../services/inbox_service.dart';

/// New followers, comments on your posts, and messages in chat rooms you
/// turned the bell on for.
class NotificationsScreen extends ConsumerWidget {
  const NotificationsScreen({super.key});

  static IconData _icon(String type) => switch (type) {
        'follow' => Icons.person_add_alt_1,
        'comment' => Icons.mode_comment_outlined,
        _ => Icons.chat_bubble_outline,
      };

  static String _when(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'Just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    if (d.inDays < 7) return '${d.inDays} d ago';
    return DateFormat('MMM d').format(t);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inbox = ref.watch(inboxProvider);
    final blocked = ref.watch(currentUserProvider)?.blockedUserIds ?? const [];
    final uid = ref.read(authServiceProvider).currentUserId;
    final service = ref.read(inboxServiceProvider);
    final unread = ref.watch(unreadCountProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          if (unread > 0 && uid != null)
            TextButton(
              onPressed: () => service.markAllRead(uid),
              child: const Text('Mark all read'),
            ),
        ],
      ),
      body: inbox.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => const Center(
          child: Padding(
            padding: EdgeInsets.all(AppTheme.lg),
            child: Text('Could not load notifications. Check your internet connection.',
                textAlign: TextAlign.center),
          ),
        ),
        data: (all) {
          final items = all.where((i) => i.actorId == null || !blocked.contains(i.actorId)).toList();
          if (items.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(AppTheme.lg),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.notifications_none, size: 64, color: Colors.grey),
                    const SizedBox(height: AppTheme.md),
                    Text('No notifications yet', style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: AppTheme.sm),
                    Text(
                      'New followers and comments on your posts appear here. '
                      'Tap the bell in a chat room to hear about its messages.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.grey),
                    ),
                  ],
                ),
              ),
            );
          }
          return ListView.separated(
            itemCount: items.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final item = items[index];
              return Dismissible(
                key: ValueKey(item.id),
                direction: DismissDirection.endToStart,
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: AppTheme.lg),
                  color: Colors.red.shade400,
                  child: const Icon(Icons.delete_outline, color: Colors.white),
                ),
                onDismissed: (_) => service.delete(item.id),
                child: ListTile(
                  tileColor: item.read ? null : AppTheme.primaryColor.withValues(alpha: 0.06),
                  leading: CircleAvatar(
                    backgroundColor: AppTheme.primaryColor.withValues(alpha: 0.12),
                    child: Icon(_icon(item.type), color: AppTheme.primaryColor),
                  ),
                  title: Text(
                    item.title,
                    style: TextStyle(fontWeight: item.read ? FontWeight.normal : FontWeight.w600),
                  ),
                  subtitle: Text(
                    item.body.isEmpty ? _when(item.updatedAt) : '${item.body}\n${_when(item.updatedAt)}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  isThreeLine: item.body.isNotEmpty,
                  trailing: item.read
                      ? null
                      : const Icon(Icons.circle, size: 10, color: AppTheme.primaryColor),
                  onTap: () {
                    if (!item.read) service.markRead(item.id);
                    context.go(item.route);
                  },
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// A bell button with the unread count, for app bars.
class NotificationBell extends ConsumerWidget {
  const NotificationBell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unread = ref.watch(unreadCountProvider);
    return IconButton(
      tooltip: unread == 0 ? 'Notifications' : '$unread unread notifications',
      onPressed: () => context.go('/notifications'),
      icon: Badge(
        isLabelVisible: unread > 0,
        label: Text(unread > 99 ? '99+' : '$unread'),
        child: Icon(unread > 0 ? Icons.notifications : Icons.notifications_outlined),
      ),
    );
  }
}
