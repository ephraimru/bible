# Supabase setup (accounts, blog, chat, following, notifications)

Faith Mission uses [Supabase](https://supabase.com) for accounts and
everything shared between members. The Bible, reading and settings also
work offline on the phone, and progress is backed up to the member's account.

## 1. Create the project (about 10 minutes)

1. Sign up at https://supabase.com and click **New project**. Name it
   `faith-mission`, choose a strong database password (keep it somewhere
   safe), and pick the region closest to your members. The **Free** plan is
   enough to start.
2. **Create the database:** open **SQL Editor** → **New query**, paste the
   whole of [`supabase/migrations/20261209000000_faith_mission.sql`](../supabase/migrations/20261209000000_faith_mission.sql)
   and click **Run**. It should finish with "Success. No rows returned".
   (Developers can instead run `supabase link` and `supabase db push`.)
3. **Email links:** Authentication → **URL Configuration** → under
   **Redirect URLs** click **Add URL** and add
   `com.faithmission.app://login-callback`. Sign-up confirmations and
   password resets then open the app.
4. **Email confirmation** (Authentication → Sign In / Providers → Email):
   - On (the default): new members confirm their email before they can log
     in. The app tells them to check their inbox.
   - Off: members can use the app straight after signing up.
5. **Send the developer two values** from Project Settings → **API**
   (both are public and safe to share):
   - **Project URL** (looks like `https://abcd1234.supabase.co`)
   - **Publishable key** (or the **anon public** key)

   They go into `lib/config/supabase_config.dart`; the next app build then
   connects to your project.

### Important limits on the free plan

- **Email:** Supabase's built-in email service only sends a few emails per
  hour, which is fine for testing but not for launch. Before publishing, add
  your own email provider under Authentication → **SMTP Settings** (for
  example Resend, Brevo or SendGrid, which have free tiers).
- **Pausing:** free projects are paused after a week without any activity.
  Resume it from the dashboard if that happens, or upgrade before launch.

## 2. Granting Bishop

Members become Bishop **automatically when they reach 1,000 followers**. To
grant it yourself (for example after someone pays to skip the ladder):

1. Authentication → **Users**: search for the member's email and copy their
   **UID**.
2. **Table Editor** → `profiles` → find the row with that `id`.
3. Change `role` to `bishop` and save.

The member's app switches to Bishop within seconds. Set `role` back to
`believer` to undo. Members can never change this themselves; the database
rejects it.

## 3. Moderation

- **Reports:** Table Editor → `reports`. Each has the reason, a short excerpt,
  the author's id and `content_path`, which says where the item is, e.g.
  `messages/<id>`, `comments/<id>` or `posts/<id>`.
- **Removing content:** open that table, find the row by `id` and delete it.
- **Banning someone:** Authentication → Users → the member → **Ban user**,
  or delete the user, which also deletes everything they posted.

## 4. What's in the database

| Table | What |
|---|---|
| `profiles` | Public profile: name, bio, title, role, follower count. Never the email. |
| `follows` | Who follows whom. Follower counts and Bishop at 1,000 are kept by the database. |
| `posts`, `post_likes`, `comments` | The blog. Only Bishops can publish; counts are kept by the database. |
| `messages` | Chat messages in the rooms `general`, `prayer`, `bible-study`, `testimonies`. |
| `room_subscriptions` | Rooms a member turned the bell on for. |
| `notifications` | New followers, comments on your posts, and messages in rooms with the bell on (grouped per room). Created by the database. |
| `progress` | Each member's private reading progress, saved verses, bookmarks, blocked people and settings, synced between their phones. |
| `reports` | Reported content; only visible in the dashboard. |

Emails and passwords are kept by Supabase Auth, not in these tables. Every
table has row-level security: members can only read and change what they are
allowed to.

## Notifications

New followers, comments and chat messages appear in the app's
**Notifications** screen (bell on Home, with an unread count). While the app
is open or was used recently, they also show as phone notifications. When the
app is fully closed, they wait in the Notifications screen until it is opened.
Members choose which phone alerts they get in Settings, and turn on each chat
room's bell themselves.

## For developers

- Local Supabase (needs Docker): `supabase start`, then `supabase db reset`
  to apply the migration.
- Database tests: `supabase test db` (row-level security, triggers).
- App integration tests run against the local stack: `flutter test`
  (they skip themselves if it isn't running).
- Build the app against the local stack:
  `flutter run --dart-define=SUPABASE_URL=http://127.0.0.1:54321 --dart-define=SUPABASE_ANON_KEY=<ANON_KEY from supabase status>`
