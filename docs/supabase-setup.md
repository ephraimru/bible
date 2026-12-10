# Supabase setup (accounts, blog, chat, following, notifications)

Faith Mission uses [Supabase](https://supabase.com) for accounts and
everything shared between members. The Bible, reading and settings also
work offline on the phone, and progress is backed up to the member's account.

> **Current setup (10 December 2026):** Faith Mission runs in the **imba**
> project (`asbrzbqgakrkwefycpyw`, Frankfurt), in its own `bible` schema.
> Steps 2–4 below are already done there, and the app is connected to it.
> imba's own tables were not changed. Note that imba creates a row in its own
> `public.profiles` for every new sign-in account, so Faith Mission members
> also appear there with an empty name.

## 1. Choose where the Bible database lives

All of Faith Mission's tables are created in their own area called `bible`
(a Postgres *schema*). The same setup file works in either place:

- **A. Its own Supabase project named "Bible"** (fully separate). The free
  plan allows **two active projects**. If you already have two (for example
  Imba and Gohamba), pause one you are not using (its Project Settings →
  General → **Pause project**; paused projects don't count) or upgrade to Pro.
- **B. Inside an existing project such as Gohamba.** Supabase gives each
  project exactly one database, and its sign-in, data API and live chat only
  work with that one, so a second database inside Gohamba could not be used
  by the app. Instead Faith Mission gets its own `bible` area in Gohamba's
  database. Gohamba's own tables are not touched, and Faith Mission cannot
  see them.

## 2. Set it up (about 10 minutes)

1. **Choice A only:** at https://supabase.com click **New project**, name it
   `Bible`, choose a strong database password (keep it somewhere safe), pick
   the region closest to your members. **Free** is enough to start.
   **Choice B:** just open the Gohamba project.
2. **Create the tables:** open **SQL Editor** → **New query**, paste the
   whole of [`supabase/migrations/20261210000000_faith_mission_bible_schema.sql`](../supabase/migrations/20261210000000_faith_mission_bible_schema.sql)
   and click **Run**. It should finish with "Success. No rows returned".
   (Developers can instead run `supabase link` and `supabase db push`.)
3. **Let the app reach them:** Project Settings → **Data API** → under
   **Exposed schemas** add `bible` and click **Save**. Without this the app
   gets "Invalid schema: bible".
4. **Email links:** Authentication → **URL Configuration** → under
   **Redirect URLs** click **Add URL** and add
   `com.faithmission.app://login-callback`. Sign-up confirmations and
   password resets then open the app. (In Gohamba, leave the existing Site
   URL and redirect URLs as they are; this only adds one.)
5. **Email confirmation** (Authentication → Sign In / Providers → Email):
   - On (the default): new members confirm their email before they can log
     in. The app tells them to check their inbox.
   - Off: members can use the app straight after signing up.
6. **Send the developer two values** from Project Settings → **API**
   (both are public and safe to share):
   - **Project URL** (looks like `https://abcd1234.supabase.co`)
   - **Publishable key** (or the **anon public** key)

   They go into `lib/config/supabase_config.dart`; the next app build then
   connects to your project.

### If you chose B (sharing Gohamba)

- **Sign-in accounts are shared.** Someone who already has a Gohamba
  account can log in to Faith Mission with the same email and password (they
  get a fresh Faith Mission profile), and the other way round. Accounts
  created from Faith Mission are tagged `"app": "faith_mission"`.
- **Deleting an account in Faith Mission** removes their Faith Mission data.
  It only deletes the sign-in account itself if it was created from Faith
  Mission, so Gohamba users never lose their Gohamba login.
- **Emails** (confirmation, password reset) use Gohamba's email templates and
  sender. Word them so they suit both apps.
- **Free-plan limits** (database size, email rate, monthly active users)
  are shared by both apps.

### Important limits on the free plan

- **Email:** Supabase's built-in email service only sends a few emails per
  hour, which is fine for testing but not for launch. Before publishing, add
  your own email provider under Authentication → **SMTP Settings** (for
  example Resend, Brevo or SendGrid, which have free tiers).
- **Pausing:** free projects are paused after a week without any activity.
  Resume it from the dashboard if that happens, or upgrade before launch.

## 3. Granting Bishop

Members become Bishop **automatically when they reach 1,000 followers**. To
grant it yourself (for example after someone pays to skip the ladder):

1. Authentication → **Users**: search for the member's email and copy their
   **UID**.
2. **Table Editor** → choose schema `bible` at the top → `profiles` → find the row with that `id`.
3. Change `role` to `bishop` and save.

The member's app switches to Bishop within seconds. Set `role` back to
`believer` to undo. Members can never change this themselves; the database
rejects it.

## 4. Moderation

- **Reports:** Table Editor → schema `bible` → `reports`. Each has the reason, a short excerpt,
  the author's id and `content_path`, which says where the item is, e.g.
  `messages/<id>`, `comments/<id>` or `posts/<id>`.
- **Removing content:** open that table, find the row by `id` and delete it.
- **Banning someone:** Authentication → Users → the member → **Ban user**,
  or delete the user, which also deletes everything they posted.

## 5. What's in the `bible` schema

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
