# Faith Mission App

A fluid mobile faith mission app built with Flutter and [Supabase](https://supabase.com). This app provides a comprehensive platform for believers to grow in their faith journey through daily Bible readings, community discussions, and spiritual growth tracking.

## Features

### Core Features
- **Daily Verse**: Receive a new Bible verse every day with beautiful backgrounds
- **KJV Bible**: Complete King James Version Bible with search and navigation
- **Blog Platform**: Read and publish faith-based articles and devotionals
- **Gospel Chat**: Community chat rooms focused on gospel discussions only

### Faith Journey Tracking
- **Role Progression**: Advance through faith roles based on consistent Bible reading
  - **Believer**: 7 consecutive days of reading
  - **Preacher**: 30 consecutive days of reading
  - **Shepherd**: 1 year (365 days) of reading
  - **Bishop**: 1000+ followers or pay to skip the ladder
- **Reading Statistics**: Track your reading habits, streaks, and progress
- **Milestones**: Celebrate achievements in your faith journey
- **Custom Titles**: Choose from various titles when you reach Bishop level

### Content Moderation
- **Automated Filtering**: Machine learning-based moderation to prevent:
  - Political discussions
  - Offensive language
  - Toxic content
- **Manual Reporting**: Users can flag inappropriate content
- **Gospel-Focused**: Ensures all discussions stay focused on the Gospel

### Premium Features
- **Advanced Search**: Enhanced Bible search capabilities
- **Offline Mode**: Download and read the Bible without internet
- **Premium Content**: Access to exclusive devotionals, commentaries, and Bible studies
- **Reading Plans**: Guided Bible reading plans
- **Custom Themes**: Personalize the app appearance
- **Ad-Free Experience**: Remove all advertisements
- **Ladder Skip**: Pay to skip the faith journey ladder and become a Bishop immediately

### Social Features
- **Follow Users**: Connect with other believers
- **Like and Save**: Bookmark your favorite verses and posts
- **Comments**: Engage with blog posts through comments
- **Chat Rooms**: Join different discussion groups

## Getting Started

**To set up your own copy (Supabase project, Android app, install), follow
[SUPABASE_SETUP.md](SUPABASE_SETUP.md).** In short:

1. Create a free Supabase project and run [`supabase/setup.sql`](supabase/setup.sql)
   in its SQL Editor.
2. Build the app with your project's URL and anon key:

```bash
flutter pub get
flutter build apk --release \
  --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=YOUR-ANON-KEY
```

Or let GitHub build it: add the `SUPABASE_URL` and `SUPABASE_ANON_KEY`
repository secrets and run the **Build Android APK** workflow. The APKs
appear under Releases.

To run it during development, use `flutter run` with the same two
`--dart-define` flags.

### Prerequisites
- Flutter SDK (stable) with Dart 3.8 or newer
- A Supabase project (free plan is fine)
- Android Studio or the Android SDK, to build for Android

## Project Structure

```
lib/
├── main.dart                    # App entry point
├── app.dart                     # App configuration
├── config/
│   ├── theme.dart               # App theme configuration
│   ├── router.dart              # Navigation routing
│   └── supabase_config.dart     # Supabase URL and key (set at build time)
├── models/                      # Data models
│   ├── user_model.dart          # User model
│   ├── verse_model.dart         # Bible verse model
│   ├── blog_model.dart          # Blog post model
│   ├── chat_model.dart          # Chat message model
│   ├── faith_journey_model.dart # Faith journey model
│   └── premium_model.dart       # Premium features model
├── services/                    # Business logic services
│   ├── auth_service.dart       # Accounts and sign-in (Supabase Auth)
│   ├── storage_service.dart    # Data: Supabase tables + on-device storage
│   ├── remote_table.dart       # Helper for Supabase JSON tables
│   ├── database_service.dart   # Higher-level data operations
│   ├── bible_service.dart      # Bible-related service
│   ├── moderation_service.dart # Content moderation service
│   ├── faith_journey_service.dart # Faith journey tracking
│   ├── notification_service.dart # Notification service
│   └── premium_service.dart     # Premium features service
├── screens/                     # App screens
│   ├── splash_screen.dart      # Splash screen
│   ├── auth/                    # Authentication screens
│   │   ├── login_screen.dart
│   │   ├── signup_screen.dart
│   │   ├── forgot_password_screen.dart
│   │   ├── reset_password_screen.dart
│   │   └── welcome_screen.dart
│   ├── home/                    # Home screens
│   │   └── home_screen.dart
│   ├── daily_verse/             # Daily verse screens
│   │   └── daily_verse_screen.dart
│   ├── bible/                   # Bible screens
│   │   ├── bible_screen.dart
│   │   ├── book_screen.dart
│   │   └── verse_detail_screen.dart
│   ├── blog/                    # Blog screens
│   │   ├── blog_screen.dart
│   │   ├── create_post_screen.dart
│   │   └── post_detail_screen.dart
│   ├── chat/                    # Chat screens
│   │   ├── chat_screen.dart
│   │   └── chat_room_screen.dart
│   ├── profile/                 # Profile screens
│   │   └── profile_screen.dart
│   ├── faith_journey/           # Faith journey screens
│   │   └── faith_journey_screen.dart
│   ├── settings/                # Settings screens
│   │   └── settings_screen.dart
│   └── premium/                 # Premium screens
│       └── premium_screen.dart
└── widgets/                     # Reusable widgets
    ├── verse_card.dart
    ├── daily_verse_section.dart
    ├── faith_progress_card.dart
    ├── faith_progress_indicator.dart
    ├── reading_streak_card.dart
    ├── quick_action_buttons.dart
    ├── book_card.dart
    ├── blog_post_card.dart
    ├── chat_room_card.dart
    ├── message_bubble.dart
    ├── comment_section.dart
    ├── profile_header.dart
    ├── stats_card.dart
    ├── role_progress_card.dart
    ├── milestone_card.dart
    ├── search_bar.dart
    └── category_chip.dart
```

## Data Models

### User
- `id`: Unique user identifier
- `email`: User email address
- `displayName`: Display name
- `photoUrl`: Profile picture URL
- `role`: Faith journey role (believer, preacher, shepherd, bishop)
- `premiumTier`: Premium subscription tier
- `followingCount`: Number of users this user follows
- `followersCount`: Number of followers
- `savedVersesCount`: Number of saved verses
- `likedVersesCount`: Number of liked verses
- `readingStats`: Reading statistics
- `consecutiveReadingDays`: Current reading streak
- `hasPaidToSkipLadder`: Whether user paid to skip the ladder
- `chosenTitle`: Custom title for Bishop users

### Verse
- `id`: Unique verse identifier
- `reference`: Verse reference (e.g., "John 3:16")
- `text`: Verse text
- `book`: Book name
- `chapter`: Chapter number
- `verse`: Verse number
- `translation`: Bible translation (KJV)
- `imageUrl`: Optional image URL
- `likes`: Number of likes
- `saves`: Number of saves
- `tags`: Verse tags

### Blog Post
- `id`: Unique post identifier
- `title`: Post title
- `content`: Post content
- `authorId`: Author user ID
- `category`: Post category
- `status`: Publication status
- `tags`: Post tags
- `views`: Number of views
- `likes`: Number of likes
- `comments`: Number of comments
- `publishedAt`: Publication date

### Chat Message
- `id`: Unique message identifier
- `roomId`: Chat room ID
- `senderId`: Sender user ID
- `content`: Message content
- `type`: Message type (text, image, voice, etc.)
- `moderationStatus`: Content moderation status
- `toxicityScore`: ML toxicity score
- `offensiveScore`: ML offensive score
- `politicalScore`: ML political score
- `requiresReview`: Whether message needs moderation review

## Data in Supabase

[`supabase/setup.sql`](supabase/setup.sql) creates everything the app needs.
Each table keeps one of the app's models as a JSON document in a `data`
column, next to the columns its security rules use:

| Table | What it holds | Who can see it |
|---|---|---|
| `profiles` | One per account, created at sign-up | Signed-in users (email addresses are never stored here) |
| `blog_posts`, `blog_comments` | Blog | Published posts: signed-in users; drafts: the author |
| `chat_rooms`, `chat_messages` | Chat (four starter rooms) | Signed-in users |
| `faith_journeys`, `reading_habits`, `reading_sessions` | Each person's progress | Only that person |
| `subscriptions`, `payments` | Premium plans | Only that person |
| `moderation_reports` | Reported messages | The reporter, and you in the dashboard |

### Security Rules

Row-level security makes sure that:
- People can only change their own profile, posts, comments and messages
  (room admins and moderators can also moderate their rooms)
- Private data (faith journey, subscriptions, payments) is visible only to its owner
- Shared counters (likes, views, follower counts, comment counts, room
  activity) are kept by database functions, so they can't be forged
- Roles and suspensions can't be changed from the app

The Bible text, daily verses and app settings are kept on the phone.

## Moderation System

The app implements a multi-layer moderation system:

1. **Automated Moderation**:
   - Uses ML-based text analysis
   - Checks for toxicity, offensive language, and political content
   - Blocks messages that violate guidelines

2. **Manual Reporting**:
   - Users can flag inappropriate content
   - Reports are reviewed by moderators

3. **Gospel Focus**:
   - Content is checked to ensure it's gospel-focused
   - Political discussions are automatically flagged

## Premium Features Implementation

Premium features are implemented using:
- Simulated purchases for now (no real payments are taken yet)
- Supabase to track subscription status, visible only to the subscriber
- Riverpod for state management

### Subscription Plans
- **Free**: Basic features
- **Basic**: Advanced search, offline mode, ad-free
- **Pro**: All basic features + commentaries, devotionals, reading plans
- **Bishop**: All features including blog posting and title selection

### One-Time Purchases
- **Ladder Skip**: Pay to become a Bishop immediately

## Notifications

The app uses local notifications for:
- Daily Bible reading reminders
- Reading streak notifications
- Milestone achievements
- New messages in chat rooms
- New blog posts from followed users

## Contributing

Contributions are welcome! Please follow these guidelines:

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Test thoroughly
5. Submit a pull request

## License

This project is licensed under the MIT License.

## Support

For support and questions, please contact the project maintainer.

---

**Note**: Before a wide release, make sure to:
1. Set up Supabase as described in [SUPABASE_SETUP.md](SUPABASE_SETUP.md), with a permanent signing key
2. Replace the sample Bible text with the full KJV text
3. Connect real payments (Google Play Billing) for premium features
4. Test all features thoroughly
