# Setting up Faith Mission with Supabase

Faith Mission keeps accounts, profiles, the blog, chat and each person's faith
journey in [Supabase](https://supabase.com). The free plan is enough to start.
The Bible text, daily verses and app settings stay on each phone.

You need to do three things:

1. Create a Supabase project and set up its database (about 5 minutes).
2. Get the Android app built with your project's details.
3. Install the app on your phone.

---

## 1. Create your Supabase project

1. Go to [supabase.com](https://supabase.com), sign up and click **New project**.
   Pick any name, a database password (save it somewhere safe) and the region
   closest to your users. The free plan is fine.
2. When the project is ready, open **SQL Editor** in the left menu and click
   **New query**.
3. Open [`supabase/setup.sql`](supabase/setup.sql) from this repository, copy
   all of it, paste it into the editor and click **Run**. You should see
   "Success. No rows returned".
   - It is safe to run again later, for example after an app update that
     changes the file.
4. Open **Authentication → URL Configuration**. Under **Redirect URLs**, click
   **Add URL** and add exactly:

   ```
   com.faithmission.app://login-callback
   ```

   This lets the links in confirmation and password-reset emails open the
   app.
5. Decide whether new users must confirm their email:
   - **On (default):** after signing up, people get an email and must tap the
     link on their phone before they can sign in. Supabase's built-in email
     service only sends a few emails per hour, so this can block sign-ups if
     several people join at once. For real use, add your own email provider
     under **Authentication → Emails → SMTP Settings**.
   - **Off (easiest for trying it out):** **Authentication → Sign In /
     Providers → Email** → turn off **Confirm email** → **Save**.
6. Find your project's connection details. In **Project Settings → API Keys**
   (or the **Connect** button at the top of the dashboard) copy:
   - the **Project URL**, like `https://abcdefghijkl.supabase.co`
   - the **anon** key (under "Legacy API keys") or the **publishable** key
     (`sb_publishable_...`)

   These two values are meant to be inside the app, so sharing them is safe:
   the security rules from `setup.sql` protect your data.

   > **Never** use or share the `service_role` key or the secret key
   > (`sb_secret_...`). Anyone who has it can read and change everything.

## 2. Get the app built

The app has your project's URL and key built into it. Choose one way.

### Option A: ask Claude to build it

Paste your **Project URL** and **anon/publishable key** into your Claude Code
session. Claude builds the APK and sends you the file.

### Option B: GitHub builds it for you (automatic, for every update)

The workflow in `.github/workflows/build-apk.yml` builds the app on GitHub and
publishes it on the repository's **Releases** page.

1. On GitHub, open the repository → **Settings → Secrets and variables →
   Actions → New repository secret**, and add:
   - `SUPABASE_URL`: your Project URL
   - `SUPABASE_ANON_KEY`: your anon or publishable key
2. Make sure the workflow file is on the `main` branch. Merge the pull request
   that adds it, if it isn't there yet.
3. Open **Actions → Build Android APK → Run workflow**. After about 10 minutes,
   the APKs appear under **Releases**. Every later change to the app on `main`
   builds a new release by itself.

#### Optional: a permanent signing key

Android only installs an update over an existing app if both were signed with
the same key. Without the secrets below, each GitHub build uses a new
temporary key, so you have to uninstall the old app before installing a new
build. Your account, posts and chats are safe in Supabase. Only on-phone items
such as Bible verse likes, notes and settings are lost.

To sign every build with the same key, create one on any computer with Java
installed:

```bash
keytool -genkey -v -keystore faith-mission.jks -keyalg RSA -keysize 2048 -validity 10000 -alias faithmission
```

Keep `faith-mission.jks` and its passwords safe. If you lose them you can
never update the app again, only reinstall it. Then add these repository
secrets:

- `ANDROID_KEYSTORE_BASE64`: the output of `base64 -w0 faith-mission.jks`
  (on macOS: `base64 -i faith-mission.jks`)
- `ANDROID_KEYSTORE_PASSWORD`: the keystore password
- `ANDROID_KEY_ALIAS`: `faithmission`
- `ANDROID_KEY_PASSWORD`: the key password (usually the same)

### Option C: build it yourself

With [Flutter](https://docs.flutter.dev/get-started/install) installed:

```bash
flutter pub get
flutter build apk --release \
  --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=YOUR-ANON-OR-PUBLISHABLE-KEY
```

The app is written to `build/app/outputs/flutter-apk/app-release.apk`. To
sign it with your own key, put the keystore in `android/` and create
`android/key.properties` (never commit either file):

```
storeFile=faith-mission.jks
storePassword=...
keyAlias=faithmission
keyPassword=...
```

## 3. Install it on your phone

1. Open the APK file (or the Releases page) on your Android phone and tap
   the APK.
2. If asked, allow your browser or file manager to **install unknown apps**.
3. Open **Faith Mission**, tap **Sign Up** and create your account.

If the app shows **Almost ready**, it was built without your Supabase details.
Build it again as described above.

---

## Running the community

- **See and edit data:** Supabase dashboard → **Table Editor**. Each table
  keeps the app's information in a `data` column.
- **Reports:** messages people report show up in the `moderation_reports`
  table.
- **Roles:** to make someone a preacher, shepherd or bishop, open their row in
  `profiles` and change `role` inside `data`. The app's own ladder (reading
  streaks) also does this as people progress.
- **Free plan pause:** Supabase pauses free projects after a week with no
  activity. Click **Restore** in the dashboard if that happens.
- **Purchases are simulated:** the premium plans and "ladder skip" in the app
  don't charge money yet. Connecting real payments (Google Play Billing) is
  separate work.

## Google sign-in (optional)

The **Continue with Google** buttons need extra setup:

1. In [Google Cloud Console](https://console.cloud.google.com/), create OAuth
   credentials ("Web application").
2. In Supabase, open **Authentication → Sign In / Providers → Google**, turn
   it on and paste the client ID and secret.
3. Add the callback URL Supabase shows you to the Google credentials.

Until then, email sign-up works, and the Google button shows an error.

## Checking a project with the automated test

`test/supabase_integration_test.dart` signs up two throwaway users and checks
the blog, chat, privacy rules, follows and account deletion. It needs a
project with **Confirm email** off:

```bash
SUPABASE_TEST_URL=https://YOUR-PROJECT.supabase.co \
SUPABASE_TEST_ANON_KEY=YOUR-ANON-KEY \
flutter test test/supabase_integration_test.dart
```
