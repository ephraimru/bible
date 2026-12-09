import 'package:faith_mission_app/models/faith_journey_model.dart';
import 'package:faith_mission_app/models/user_model.dart';
import 'package:faith_mission_app/services/progress_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';


void main() {
  group('mergeJourneys', () {
    final monday = DateTime(2026, 11, 23, 8);
    final tuesday = DateTime(2026, 11, 24, 21);

    test('keeps every chapter and the latest streak, and recounts books', () {
      final phone = FaithJourney(
        userId: 'u',
        currentRole: UserRole.believer,
        chaptersCompleted: const ['John 1', 'John 2'],
        consecutiveDays: 4,
        longestStreak: 9,
        totalDaysRead: 20,
        versesRead: 100,
        lastReadingDate: monday,
      );
      final tablet = FaithJourney(
        userId: 'u',
        currentRole: UserRole.preacher,
        chaptersCompleted: const ['John 2', 'Psalms 23'],
        consecutiveDays: 31,
        longestStreak: 31,
        totalDaysRead: 18,
        versesRead: 80,
        lastReadingDate: tuesday,
        hasReachedPreacher: true,
      );
      final merged = ProgressSyncService.mergeJourneys(phone, tablet);
      expect(merged.chaptersCompleted, ['John 1', 'John 2', 'Psalms 23']);
      expect(merged.chaptersRead, 3);
      expect(merged.bookProgress, {'John': 2, 'Psalms': 1});
      expect(merged.consecutiveDays, 31, reason: 'tablet read most recently');
      expect(merged.lastReadingDate, tuesday);
      expect(merged.longestStreak, 31);
      expect(merged.totalDaysRead, 20);
      expect(merged.versesRead, 100);
      expect(merged.currentRole, UserRole.preacher);
      expect(merged.hasReachedPreacher, isTrue);
    });

    test('never takes Bishop or follower count from the synced copy', () {
      const local = FaithJourney(userId: 'u', currentRole: UserRole.believer, followerCount: 7);
      const remote = FaithJourney(userId: 'u', currentRole: UserRole.bishop, followerCount: 5000);
      final merged = ProgressSyncService.mergeJourneys(local, remote);
      expect(merged.currentRole, isNot(UserRole.bishop));
      expect(merged.followerCount, 7);
    });

    test('a Bishop stays a Bishop', () {
      const local = FaithJourney(userId: 'u', currentRole: UserRole.bishop);
      const remote = FaithJourney(userId: 'u', currentRole: UserRole.preacher);
      expect(ProgressSyncService.mergeJourneys(local, remote).currentRole, UserRole.bishop);
    });
  });
}
