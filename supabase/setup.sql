-- Faith Mission: Supabase database setup.
--
-- Run this whole file once in your Supabase project:
--   Dashboard -> SQL Editor -> New query -> paste -> Run.
-- It is safe to run again after updates; it only creates what is missing
-- and replaces functions and policies.
--
-- Design: each table keeps the app's model as a JSON document in `data`,
-- plus a few real columns (owner, parent IDs) that the security rules use.
-- The app's public "anon" key is inside every copy of the app, so the rules
-- below are what protect the data: nobody can change another person's
-- profile, posts or messages. Shared counters (likes, followers, views,
-- comment counts, room activity) are changed only by the functions and
-- triggers in this file, never directly by the app.

-- ============================================================
-- Helpers
-- ============================================================

-- Adds or removes a text value in a JSON array (no duplicates).
create or replace function public.jsonb_array_toggle(arr jsonb, val text, add_it boolean)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select coalesce(jsonb_agg(distinct e), '[]'::jsonb)
  from (
    select e from jsonb_array_elements_text(
      case when jsonb_typeof(arr) = 'array' then arr else '[]'::jsonb end) e
    where e <> val
    union all
    select val where add_it
  ) s(e)
$$;

-- Copies key columns into the JSON document, so the document can never
-- claim a different owner or ID than the row. Arguments come in pairs:
-- (json key, column name).
create or replace function public.sync_doc_keys()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  i int := 0;
begin
  new.data := coalesce(new.data, '{}'::jsonb);
  while i < tg_nargs loop
    new.data := jsonb_set(new.data, array[tg_argv[i]], to_jsonb(new) -> tg_argv[i + 1]);
    i := i + 2;
  end loop;
  return new;
end
$$;

-- Keeps server-managed JSON keys (counters etc.) out of the app's reach.
-- On insert they are removed (the app's defaults apply); on update the
-- previous values are kept. Functions in this file set app.trusted to
-- bypass this. Arguments: the protected keys.
create or replace function public.keep_server_fields()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  k text;
begin
  if coalesce(current_setting('app.trusted', true), '') = 'on' then
    return new;
  end if;
  foreach k in array tg_argv loop
    new.data := new.data - k;
    if tg_op = 'UPDATE' and old.data ? k then
      new.data := jsonb_set(new.data, array[k], old.data -> k);
    end if;
  end loop;
  return new;
end
$$;

create or replace function public.touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end
$$;

-- ============================================================
-- Tables
-- ============================================================

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.blog_posts (
  id text primary key,
  author_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.blog_comments (
  id text primary key,
  post_id text not null references public.blog_posts(id) on delete cascade,
  author_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists blog_comments_post_id_idx on public.blog_comments(post_id);

create table if not exists public.chat_rooms (
  id text primary key,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.chat_messages (
  id text primary key,
  room_id text not null references public.chat_rooms(id) on delete cascade,
  sender_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists chat_messages_room_created_idx
  on public.chat_messages(room_id, created_at);

create table if not exists public.moderation_reports (
  id text primary key,
  reported_by uuid not null default auth.uid() references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Private, per-user tables.
create table if not exists public.faith_journeys (
  user_id uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.reading_habits (
  user_id uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.reading_sessions (
  id text primary key,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists reading_sessions_user_idx on public.reading_sessions(user_id);

create table if not exists public.subscriptions (
  id text primary key,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists subscriptions_user_idx on public.subscriptions(user_id);

create table if not exists public.payments (
  id text primary key,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists payments_user_idx on public.payments(user_id);

-- ============================================================
-- Triggers that keep documents consistent
-- ============================================================

do $$
declare
  t text;
begin
  foreach t in array array['profiles', 'blog_posts', 'blog_comments', 'chat_rooms',
      'chat_messages', 'moderation_reports', 'faith_journeys', 'reading_habits',
      'reading_sessions', 'subscriptions', 'payments'] loop
    execute format('drop trigger if exists touch_updated_at on public.%I', t);
    execute format('create trigger touch_updated_at before update on public.%I
      for each row execute function public.touch_updated_at()', t);
  end loop;
end
$$;

drop trigger if exists sync_doc_keys on public.profiles;
create trigger sync_doc_keys before insert or update on public.profiles
  for each row execute function public.sync_doc_keys('id', 'id');

drop trigger if exists sync_doc_keys on public.blog_posts;
create trigger sync_doc_keys before insert or update on public.blog_posts
  for each row execute function public.sync_doc_keys('id', 'id', 'authorId', 'author_id');

drop trigger if exists sync_doc_keys on public.blog_comments;
create trigger sync_doc_keys before insert or update on public.blog_comments
  for each row execute function public.sync_doc_keys(
    'id', 'id', 'postId', 'post_id', 'authorId', 'author_id');

drop trigger if exists sync_doc_keys on public.chat_rooms;
create trigger sync_doc_keys before insert or update on public.chat_rooms
  for each row execute function public.sync_doc_keys('id', 'id');

drop trigger if exists sync_doc_keys on public.chat_messages;
create trigger sync_doc_keys before insert or update on public.chat_messages
  for each row execute function public.sync_doc_keys(
    'id', 'id', 'roomId', 'room_id', 'senderId', 'sender_id');

drop trigger if exists sync_doc_keys on public.moderation_reports;
create trigger sync_doc_keys before insert or update on public.moderation_reports
  for each row execute function public.sync_doc_keys('id', 'id', 'reportedBy', 'reported_by');

drop trigger if exists sync_doc_keys on public.faith_journeys;
create trigger sync_doc_keys before insert or update on public.faith_journeys
  for each row execute function public.sync_doc_keys('userId', 'user_id');

drop trigger if exists sync_doc_keys on public.reading_habits;
create trigger sync_doc_keys before insert or update on public.reading_habits
  for each row execute function public.sync_doc_keys('userId', 'user_id');

drop trigger if exists sync_doc_keys on public.reading_sessions;
create trigger sync_doc_keys before insert or update on public.reading_sessions
  for each row execute function public.sync_doc_keys('id', 'id', 'userId', 'user_id');

drop trigger if exists sync_doc_keys on public.subscriptions;
create trigger sync_doc_keys before insert or update on public.subscriptions
  for each row execute function public.sync_doc_keys('id', 'id', 'userId', 'user_id');

drop trigger if exists sync_doc_keys on public.payments;
create trigger sync_doc_keys before insert or update on public.payments
  for each row execute function public.sync_doc_keys('id', 'id', 'userId', 'user_id');

-- Server-managed fields.
drop trigger if exists keep_server_fields on public.profiles;
create trigger keep_server_fields before insert or update on public.profiles
  for each row execute function public.keep_server_fields(
    'email', 'followersCount', 'followingCount', 'followingUserIds',
    'role', 'status', 'suspensionEndDate');

drop trigger if exists keep_server_fields on public.blog_posts;
create trigger keep_server_fields before insert or update on public.blog_posts
  for each row execute function public.keep_server_fields(
    'likes', 'likedBy', 'bookmarkedBy', 'views', 'comments');

drop trigger if exists keep_server_fields on public.blog_comments;
create trigger keep_server_fields before insert or update on public.blog_comments
  for each row execute function public.keep_server_fields('likes');

drop trigger if exists keep_server_fields on public.chat_rooms;
create trigger keep_server_fields before insert or update on public.chat_rooms
  for each row execute function public.keep_server_fields(
    'memberIds', 'memberJoinDates', 'messageCount', 'lastMessageAt', 'lastMessageId',
    'lastMessageSenderId', 'lastMessageContent');

drop trigger if exists keep_server_fields on public.chat_messages;
create trigger keep_server_fields before insert or update on public.chat_messages
  for each row execute function public.keep_server_fields('likes', 'likedBy');

-- New sign-ups get a profile automatically (also works when email
-- confirmation is turned on).
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, data)
  values (
    new.id,
    jsonb_build_object(
      'displayName', coalesce(nullif(new.raw_user_meta_data ->> 'display_name', ''),
                              split_part(new.email, '@', 1)),
      'createdAt', now(),
      'updatedAt', now()
    )
  )
  on conflict (id) do nothing;
  return new;
end
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Comment count on posts.
create or replace function public.refresh_post_comment_count()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  pid text := coalesce(new.post_id, old.post_id);
  prev text := coalesce(current_setting('app.trusted', true), '');
begin
  perform set_config('app.trusted', 'on', true);
  update public.blog_posts
     set data = jsonb_set(data, '{comments}', to_jsonb(
       (select count(*) from public.blog_comments c
         where c.post_id = pid and coalesce((c.data ->> 'isDeleted')::boolean, false) = false)))
   where id = pid;
  perform set_config('app.trusted', prev, true);
  return null;
end
$$;

drop trigger if exists refresh_post_comment_count on public.blog_comments;
create trigger refresh_post_comment_count after insert or delete or update on public.blog_comments
  for each row execute function public.refresh_post_comment_count();

-- Room activity when a message is posted.
create or replace function public.on_chat_message_created()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  prev text := coalesce(current_setting('app.trusted', true), '');
begin
  perform set_config('app.trusted', 'on', true);
  update public.chat_rooms
     set data = data || jsonb_build_object(
       'lastMessageId', new.id,
       'lastMessageSenderId', new.sender_id,
       'lastMessageContent', left(coalesce(new.data ->> 'content', ''), 200),
       'lastMessageAt', new.created_at,
       'messageCount', coalesce((data ->> 'messageCount')::int, 0) + 1)
   where id = new.room_id;
  perform set_config('app.trusted', prev, true);
  return null;
end
$$;

drop trigger if exists on_chat_message_created on public.chat_messages;
create trigger on_chat_message_created after insert on public.chat_messages
  for each row execute function public.on_chat_message_created();

-- ============================================================
-- Row-level security
-- ============================================================

alter table public.profiles enable row level security;
alter table public.blog_posts enable row level security;
alter table public.blog_comments enable row level security;
alter table public.chat_rooms enable row level security;
alter table public.chat_messages enable row level security;
alter table public.moderation_reports enable row level security;
alter table public.faith_journeys enable row level security;
alter table public.reading_habits enable row level security;
alter table public.reading_sessions enable row level security;
alter table public.subscriptions enable row level security;
alter table public.payments enable row level security;

-- Profiles: any signed-in user can view; only you can change yours.
drop policy if exists "profiles read" on public.profiles;
create policy "profiles read" on public.profiles
  for select to authenticated using (true);
drop policy if exists "profiles insert own" on public.profiles;
create policy "profiles insert own" on public.profiles
  for insert to authenticated with check (id = auth.uid());
drop policy if exists "profiles update own" on public.profiles;
create policy "profiles update own" on public.profiles
  for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
drop policy if exists "profiles delete own" on public.profiles;
create policy "profiles delete own" on public.profiles
  for delete to authenticated using (id = auth.uid());

-- Blog posts: published posts are visible to signed-in users; drafts only
-- to their author. Only the author can change or delete a post.
drop policy if exists "posts read" on public.blog_posts;
create policy "posts read" on public.blog_posts
  for select to authenticated
  using (data ->> 'status' = 'published' or author_id = auth.uid());
drop policy if exists "posts insert own" on public.blog_posts;
create policy "posts insert own" on public.blog_posts
  for insert to authenticated with check (author_id = auth.uid());
drop policy if exists "posts update own" on public.blog_posts;
create policy "posts update own" on public.blog_posts
  for update to authenticated using (author_id = auth.uid()) with check (author_id = auth.uid());
drop policy if exists "posts delete own" on public.blog_posts;
create policy "posts delete own" on public.blog_posts
  for delete to authenticated using (author_id = auth.uid());

-- Comments.
drop policy if exists "comments read" on public.blog_comments;
create policy "comments read" on public.blog_comments
  for select to authenticated using (true);
drop policy if exists "comments insert own" on public.blog_comments;
create policy "comments insert own" on public.blog_comments
  for insert to authenticated with check (author_id = auth.uid());
drop policy if exists "comments update own" on public.blog_comments;
create policy "comments update own" on public.blog_comments
  for update to authenticated using (author_id = auth.uid()) with check (author_id = auth.uid());
drop policy if exists "comments delete own" on public.blog_comments;
create policy "comments delete own" on public.blog_comments
  for delete to authenticated using (author_id = auth.uid());

-- Chat rooms: visible to all signed-in users; the creator or a room admin
-- can edit or delete a room.
create or replace function public.is_room_admin(p_room_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.chat_rooms r
     where r.id = p_room_id
       and (r.created_by = auth.uid()
            or coalesce(r.data -> 'adminIds', '[]'::jsonb) ? auth.uid()::text
            or coalesce(r.data -> 'moderatorIds', '[]'::jsonb) ? auth.uid()::text)
  )
$$;

drop policy if exists "rooms read" on public.chat_rooms;
create policy "rooms read" on public.chat_rooms
  for select to authenticated using (true);
drop policy if exists "rooms insert own" on public.chat_rooms;
create policy "rooms insert own" on public.chat_rooms
  for insert to authenticated with check (created_by = auth.uid());
drop policy if exists "rooms update admin" on public.chat_rooms;
create policy "rooms update admin" on public.chat_rooms
  for update to authenticated using (public.is_room_admin(id));
drop policy if exists "rooms delete admin" on public.chat_rooms;
create policy "rooms delete admin" on public.chat_rooms
  for delete to authenticated using (public.is_room_admin(id));

-- Chat messages: you post as yourself; you (or a room moderator) can edit
-- or delete a message.
drop policy if exists "messages read" on public.chat_messages;
create policy "messages read" on public.chat_messages
  for select to authenticated using (true);
drop policy if exists "messages insert own" on public.chat_messages;
create policy "messages insert own" on public.chat_messages
  for insert to authenticated with check (sender_id = auth.uid());
drop policy if exists "messages update own or moderator" on public.chat_messages;
create policy "messages update own or moderator" on public.chat_messages
  for update to authenticated
  using (sender_id = auth.uid() or public.is_room_admin(room_id));
drop policy if exists "messages delete own or moderator" on public.chat_messages;
create policy "messages delete own or moderator" on public.chat_messages
  for delete to authenticated
  using (sender_id = auth.uid() or public.is_room_admin(room_id));

-- Moderation reports: you can file reports and see your own. Review them
-- in the Supabase dashboard (Table Editor -> moderation_reports).
drop policy if exists "reports insert own" on public.moderation_reports;
create policy "reports insert own" on public.moderation_reports
  for insert to authenticated with check (reported_by = auth.uid());
drop policy if exists "reports read own" on public.moderation_reports;
create policy "reports read own" on public.moderation_reports
  for select to authenticated using (reported_by = auth.uid());

-- Private tables: only the owner, for everything.
do $$
declare
  t text;
begin
  foreach t in array array['faith_journeys', 'reading_habits', 'reading_sessions',
      'subscriptions', 'payments'] loop
    execute format('drop policy if exists "owner only" on public.%I', t);
    execute format('create policy "owner only" on public.%I for all to authenticated
      using (user_id = auth.uid()) with check (user_id = auth.uid())', t);
  end loop;
end
$$;

-- ============================================================
-- Functions the app calls (shared counters and membership)
-- ============================================================

create or replace function public.set_post_reaction(p_post_id text, p_field text, p_on boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid text := auth.uid()::text;
begin
  if uid is null then raise exception 'Not signed in'; end if;
  if p_field not in ('likedBy', 'bookmarkedBy') then raise exception 'Unknown field'; end if;
  perform set_config('app.trusted', 'on', true);
  if p_field = 'likedBy' then
    update public.blog_posts
       set data = jsonb_set(data, '{likedBy}',
                    public.jsonb_array_toggle(data -> 'likedBy', uid, p_on))
     where id = p_post_id and data ->> 'status' = 'published';
    update public.blog_posts
       set data = jsonb_set(data, '{likes}', to_jsonb(jsonb_array_length(data -> 'likedBy')))
     where id = p_post_id;
  else
    update public.blog_posts
       set data = jsonb_set(data, '{bookmarkedBy}',
                    public.jsonb_array_toggle(data -> 'bookmarkedBy', uid, p_on))
     where id = p_post_id and data ->> 'status' = 'published';
  end if;
  perform set_config('app.trusted', '', true);
end
$$;

create or replace function public.increment_post_views(p_post_id text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  perform set_config('app.trusted', 'on', true);
  update public.blog_posts
     set data = jsonb_set(data, '{views}', to_jsonb(coalesce((data ->> 'views')::int, 0) + 1))
   where id = p_post_id and data ->> 'status' = 'published';
  perform set_config('app.trusted', '', true);
end
$$;

create or replace function public.set_comment_like(p_comment_id text, p_on boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  perform set_config('app.trusted', 'on', true);
  update public.blog_comments
     set data = jsonb_set(data, '{likes}',
                  public.jsonb_array_toggle(data -> 'likes', auth.uid()::text, p_on))
   where id = p_comment_id;
  perform set_config('app.trusted', '', true);
end
$$;

create or replace function public.set_message_like(p_message_id text, p_on boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  perform set_config('app.trusted', 'on', true);
  update public.chat_messages
     set data = jsonb_set(data, '{likedBy}',
                  public.jsonb_array_toggle(data -> 'likedBy', auth.uid()::text, p_on))
   where id = p_message_id;
  update public.chat_messages
     set data = jsonb_set(data, '{likes}', to_jsonb(jsonb_array_length(data -> 'likedBy')))
   where id = p_message_id;
  perform set_config('app.trusted', '', true);
end
$$;

create or replace function public.set_room_membership(p_room_id text, p_join boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid text := auth.uid()::text;
begin
  if uid is null then raise exception 'Not signed in'; end if;
  perform set_config('app.trusted', 'on', true);
  update public.chat_rooms
     set data = jsonb_set(
           jsonb_set(data, '{memberIds}',
             public.jsonb_array_toggle(data -> 'memberIds', uid, p_join)),
           '{memberJoinDates}',
           case when p_join
             then coalesce(data -> 'memberJoinDates', '{}'::jsonb) || jsonb_build_object(uid, now())
             else coalesce(data -> 'memberJoinDates', '{}'::jsonb) - uid
           end)
   where id = p_room_id;
  perform set_config('app.trusted', '', true);
end
$$;

-- Follow or unfollow another user. Follower counts are recalculated from
-- everyone's following lists, so they cannot drift or be forged.
create or replace function public.set_following(p_target uuid, p_follow boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  following jsonb;
begin
  if me is null then raise exception 'Not signed in'; end if;
  if p_target = me then raise exception 'You cannot follow yourself'; end if;

  select public.jsonb_array_toggle(data -> 'followingUserIds', p_target::text, p_follow)
    into following
    from public.profiles where id = me;

  perform set_config('app.trusted', 'on', true);
  update public.profiles
     set data = data || jsonb_build_object(
       'followingUserIds', following,
       'followingCount', jsonb_array_length(following))
   where id = me;
  update public.profiles
     set data = jsonb_set(data, '{followersCount}', to_jsonb(
       (select count(*) from public.profiles p
         where coalesce(p.data -> 'followingUserIds', '[]'::jsonb) ? p_target::text)))
   where id = p_target;
  perform set_config('app.trusted', '', true);
end
$$;

-- Deletes the signed-in user's account and all of their data.
create or replace function public.delete_my_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  delete from auth.users where id = auth.uid();
end
$$;

-- Only signed-in users may call the app's functions.
revoke execute on function public.set_post_reaction(text, text, boolean) from public, anon;
revoke execute on function public.increment_post_views(text) from public, anon;
revoke execute on function public.set_comment_like(text, boolean) from public, anon;
revoke execute on function public.set_message_like(text, boolean) from public, anon;
revoke execute on function public.set_room_membership(text, boolean) from public, anon;
revoke execute on function public.set_following(uuid, boolean) from public, anon;
revoke execute on function public.delete_my_account() from public, anon;
grant execute on function public.set_post_reaction(text, text, boolean) to authenticated;
grant execute on function public.increment_post_views(text) to authenticated;
grant execute on function public.set_comment_like(text, boolean) to authenticated;
grant execute on function public.set_message_like(text, boolean) to authenticated;
grant execute on function public.set_room_membership(text, boolean) to authenticated;
grant execute on function public.set_following(uuid, boolean) to authenticated;
grant execute on function public.delete_my_account() to authenticated;

-- ============================================================
-- Live updates (chat, profile, faith journey, reading habits)
-- ============================================================

do $$
declare
  t text;
begin
  foreach t in array array['chat_messages', 'chat_rooms', 'profiles', 'faith_journeys',
      'reading_habits'] loop
    if not exists (
      select 1 from pg_publication_tables
       where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end
$$;

-- ============================================================
-- Starter chat rooms
-- ============================================================

insert into public.chat_rooms (id, created_by, data) values
  ('general', null, jsonb_build_object(
    'name', 'Gospel Discussions', 'type', 'general',
    'description', 'Talk about the Gospel with believers everywhere.',
    'createdAt', now())),
  ('prayer', null, jsonb_build_object(
    'name', 'Prayer Requests', 'type', 'prayerGroup',
    'description', 'Share prayer requests and pray for one another.',
    'createdAt', now())),
  ('bible-study', null, jsonb_build_object(
    'name', 'Bible Study', 'type', 'bibleStudy',
    'description', 'Study the Scriptures together, chapter by chapter.',
    'createdAt', now())),
  ('testimonies', null, jsonb_build_object(
    'name', 'Testimonies', 'type', 'testimonies',
    'description', 'Share what God has done in your life.',
    'createdAt', now()))
on conflict (id) do nothing;
