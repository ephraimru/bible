import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'auth_service.dart';

final socialServiceProvider = Provider<SocialService>((ref) {
  return SocialService(ref.read(supabaseClientProvider));
});

/// A member's public profile, as other members see it.
class MemberProfile {
  const MemberProfile({
    required this.uid,
    required this.displayName,
    this.bio,
    this.chosenTitle,
    this.role = 'believer',
    this.followersCount = 0,
  });

  final String uid;
  final String displayName;
  final String? bio;
  final String? chosenTitle;
  final String role;
  final int followersCount;

  String get fullName => chosenTitle == null ? displayName : '$chosenTitle $displayName';

  factory MemberProfile.fromRow(Map<String, dynamic> row) => MemberProfile(
        uid: row['id'] as String,
        displayName: (row['display_name'] as String?) ?? 'Member',
        bio: row['bio'] as String?,
        chosenTitle: row['chosen_title'] as String?,
        role: (row['role'] as String?) ?? 'believer',
        followersCount: (row['followers_count'] as num?)?.toInt() ?? 0,
      );
}

/// Following other members (table `follows`).
///
/// The database keeps each member's `followers_count`, promotes members to
/// Bishop at [bishopFollowers] followers and notifies them of new followers;
/// the app only adds and removes follow rows.
class SocialService {
  SocialService(this._client);

  final SupabaseClient _client;

  static const int bishopFollowers = 1000;

  Stream<MemberProfile?> watchProfile(String uid) => _client
      .from('profiles')
      .stream(primaryKey: ['id'])
      .eq('id', uid)
      .map((rows) => rows.isEmpty ? null : MemberProfile.fromRow(rows.first));

  /// Ids of the members [uid] follows, live.
  Stream<Set<String>> watchFollowing(String uid) => _client
      .from('follows')
      .stream(primaryKey: ['follower_id', 'followee_id'])
      .eq('follower_id', uid)
      .map((rows) => rows.map((r) => r['followee_id'] as String).toSet());

  Stream<bool> watchIsFollowing({required String me, required String target}) =>
      watchFollowing(me).map((ids) => ids.contains(target));

  Stream<int> watchFollowingCount(String uid) => watchFollowing(uid).map((ids) => ids.length);

  Future<void> follow({required String me, required String target}) async {
    if (me == target) return;
    await _client
        .from('follows')
        .upsert({'follower_id': me, 'followee_id': target}, ignoreDuplicates: true);
  }

  Future<void> unfollow({required String me, required String target}) =>
      _client.from('follows').delete().match({'follower_id': me, 'followee_id': target});

  /// Public names for a set of member ids (for the blocked-people list).
  Future<Map<String, String>> displayNames(Iterable<String> ids) async {
    if (ids.isEmpty) return {};
    final rows = await _client.from('profiles').select('id, display_name').inFilter('id', ids.toList());
    return {for (final r in rows) r['id'] as String: r['display_name'] as String};
  }
}
