-- Faith Mission database: accounts' public profiles, following, blog, chat,
-- reports, reading-progress sync and notifications.
--
-- Everything lives in its own schema, `bible`, so it can share a Supabase
-- project with another app without touching that app's tables. Sign-in
-- accounts (auth.users) are shared with the project; nothing here changes the
-- auth schema.
--
-- Security model
-- * Every table has row-level security. The app talks to the database as the
--   "authenticated" role; members can only read and write what the policies
--   below allow.
-- * Counters (followers, likes, comments, views), Bishop promotion at 1,000
--   followers, and notifications are maintained by triggers, never by the app.
-- * The admin edits data in the Supabase dashboard (Table Editor / SQL), which
--   runs as an administrator and is not limited by the member rules. For
--   example, setting profiles.role to 'bishop' grants Bishop.

create schema bible;

-- ------------------------------------------------------------------ helpers

-- True when the current statement comes from a member through the API (not
-- from the dashboard or from one of the trusted trigger functions below).
create or replace function bible.is_member_request()
returns boolean
language sql
stable
as $$
  select current_user in ('authenticated', 'anon');
$$;

-- -------------------------------------------------------------- profiles

create table bible.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 80),
  bio text check (bio is null or char_length(bio) <= 300),
  chosen_title text check (chosen_title is null or char_length(chosen_title) <= 40),
  role text not null default 'believer'
    check (role in ('believer', 'preacher', 'shepherd', 'bishop')),
  has_paid_to_skip_ladder boolean not null default false,
  can_post_on_blog boolean not null default false,
  followers_count integer not null default 0 check (followers_count >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
comment on table bible.profiles is
  'Faith Mission public profile of each member. Never contains the email. Set role to ''bishop'' here to grant Bishop.';

alter table bible.profiles enable row level security;

create policy "Members can read profiles"
  on bible.profiles for select to authenticated using (true);
create policy "Members can update their own profile"
  on bible.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- The app creates its profile on the member's first sign-in. It always starts
-- as a Believer with no followers and no paid privileges.
create policy "Members create their own profile"
  on bible.profiles for insert to authenticated
  with check (id = (select auth.uid()));

create or replace function bible.guard_profile_insert()
returns trigger
language plpgsql
as $$
begin
  if bible.is_member_request() then
    new.role := 'believer';
    new.has_paid_to_skip_ladder := false;
    new.can_post_on_blog := false;
    new.followers_count := 0;
    new.created_at := now();
  end if;
  new.updated_at := now();
  return new;
end;
$$;

create trigger guard_profile_insert
  before insert on bible.profiles
  for each row execute function bible.guard_profile_insert();

-- Members may edit their name, bio, title and reading role (Believer,
-- Preacher, Shepherd). They can never grant or remove Bishop, or change the
-- paid flag, blog permission or follower count.
create or replace function bible.guard_profile_update()
returns trigger
language plpgsql
as $$
begin
  if bible.is_member_request() then
    if new.id is distinct from old.id
       or new.followers_count is distinct from old.followers_count
       or new.has_paid_to_skip_ladder is distinct from old.has_paid_to_skip_ladder
       or new.can_post_on_blog is distinct from old.can_post_on_blog
       or new.created_at is distinct from old.created_at then
      raise exception 'These profile fields can only be changed by the admin'
        using errcode = '42501';
    end if;
    if new.role is distinct from old.role and (new.role = 'bishop' or old.role = 'bishop') then
      raise exception 'Only the admin, or reaching 1,000 followers, changes Bishop status'
        using errcode = '42501';
    end if;
  end if;
  new.updated_at := now();
  return new;
end;
$$;

create trigger guard_profile_update
  before update on bible.profiles
  for each row execute function bible.guard_profile_update();

create or replace function bible.can_post(uid uuid)
returns boolean
language sql
stable
security definer
set search_path = bible
as $$
  select exists (
    select 1 from bible.profiles
    where id = uid and (role = 'bishop' or can_post_on_blog)
  );
$$;

-- --------------------------------------------------------------- follows

create table bible.follows (
  follower_id uuid not null references bible.profiles (id) on delete cascade,
  followee_id uuid not null references bible.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (follower_id, followee_id),
  check (follower_id <> followee_id)
);
create index follows_followee_idx on bible.follows (followee_id);

alter table bible.follows enable row level security;

create policy "Members can see follows"
  on bible.follows for select to authenticated using (true);
create policy "Members follow as themselves"
  on bible.follows for insert to authenticated with check (follower_id = (select auth.uid()));
create policy "Members unfollow as themselves"
  on bible.follows for delete to authenticated using (follower_id = (select auth.uid()));

-- ---------------------------------------------------------- notifications

create table bible.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references bible.profiles (id) on delete cascade,
  type text not null check (type in ('follow', 'comment', 'message')),
  actor_id uuid references bible.profiles (id) on delete set null,
  actor_name text,
  post_id uuid,
  room_id text,
  excerpt text,
  count integer not null default 1,
  read boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index notifications_user_idx on bible.notifications (user_id, updated_at desc);
-- One open (unread) chat notification per member and room: new messages
-- update it instead of adding more.
create unique index notifications_unread_room_idx
  on bible.notifications (user_id, room_id)
  where type = 'message' and not read;

alter table bible.notifications enable row level security;

create policy "Members read their own notifications"
  on bible.notifications for select to authenticated using (user_id = (select auth.uid()));
create policy "Members mark their own notifications read"
  on bible.notifications for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Members delete their own notifications"
  on bible.notifications for delete to authenticated using (user_id = (select auth.uid()));

-- Only the "read" flag can be changed by members; rows are created by triggers.
revoke insert, update on bible.notifications from anon, authenticated;
grant update (read) on bible.notifications to authenticated;

-- Follower counts, automatic Bishop at 1,000 followers, and the
-- "new follower" notification.
create or replace function bible.on_follow_change()
returns trigger
language plpgsql
security definer
set search_path = bible
as $$
begin
  if tg_op = 'INSERT' then
    update bible.profiles
       set followers_count = followers_count + 1,
           role = case when followers_count + 1 >= 1000 then 'bishop' else role end
     where id = new.followee_id;
    insert into bible.notifications (user_id, type, actor_id, actor_name)
    select new.followee_id, 'follow', p.id,
           coalesce(p.chosen_title || ' ', '') || p.display_name
      from bible.profiles p where p.id = new.follower_id;
    return new;
  else
    update bible.profiles
       set followers_count = greatest(followers_count - 1, 0)
     where id = old.followee_id;
    return old;
  end if;
end;
$$;

create trigger on_follow_change
  after insert or delete on bible.follows
  for each row execute function bible.on_follow_change();

-- ------------------------------------------------------------------ blog

create table bible.posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null default auth.uid() references bible.profiles (id) on delete cascade,
  author_name text not null check (char_length(author_name) between 1 and 120),
  title text not null check (char_length(title) between 1 and 200),
  content text not null check (char_length(content) between 1 and 20000),
  excerpt text check (excerpt is null or char_length(excerpt) <= 500),
  category text not null,
  tags text[] not null default '{}',
  status text not null default 'published' check (status in ('draft', 'published', 'archived')),
  reading_time integer not null default 1,
  likes_count integer not null default 0,
  comments_count integer not null default 0,
  views integer not null default 0,
  published_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index posts_published_idx on bible.posts (published_at desc);
create index posts_author_idx on bible.posts (author_id);

alter table bible.posts enable row level security;

create policy "Members read published posts"
  on bible.posts for select to authenticated
  using (status = 'published' or author_id = (select auth.uid()));
create policy "Bishops publish posts"
  on bible.posts for insert to authenticated
  with check (author_id = (select auth.uid()) and bible.can_post((select auth.uid())));
create policy "Authors edit their posts"
  on bible.posts for update to authenticated
  using (author_id = (select auth.uid())) with check (author_id = (select auth.uid()));
create policy "Authors delete their posts"
  on bible.posts for delete to authenticated using (author_id = (select auth.uid()));

-- Members can't set counters or back-date posts.
create or replace function bible.guard_post_write()
returns trigger
language plpgsql
as $$
begin
  if bible.is_member_request() then
    if tg_op = 'INSERT' then
      new.likes_count := 0;
      new.comments_count := 0;
      new.views := 0;
      new.published_at := now();
      new.created_at := now();
    else
      new.author_id := old.author_id;
      new.likes_count := old.likes_count;
      new.comments_count := old.comments_count;
      new.views := old.views;
      new.published_at := old.published_at;
      new.created_at := old.created_at;
    end if;
  end if;
  new.updated_at := now();
  return new;
end;
$$;

create trigger guard_post_write
  before insert or update on bible.posts
  for each row execute function bible.guard_post_write();

create table bible.post_likes (
  post_id uuid not null references bible.posts (id) on delete cascade,
  user_id uuid not null default auth.uid() references bible.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (post_id, user_id)
);

alter table bible.post_likes enable row level security;

create policy "Members see likes"
  on bible.post_likes for select to authenticated using (true);
create policy "Members like as themselves"
  on bible.post_likes for insert to authenticated with check (user_id = (select auth.uid()));
create policy "Members unlike as themselves"
  on bible.post_likes for delete to authenticated using (user_id = (select auth.uid()));

create or replace function bible.on_like_change()
returns trigger
language plpgsql
security definer
set search_path = bible
as $$
begin
  if tg_op = 'INSERT' then
    update bible.posts set likes_count = likes_count + 1 where id = new.post_id;
    return new;
  else
    update bible.posts set likes_count = greatest(likes_count - 1, 0) where id = old.post_id;
    return old;
  end if;
end;
$$;

create trigger on_like_change
  after insert or delete on bible.post_likes
  for each row execute function bible.on_like_change();

create table bible.comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references bible.posts (id) on delete cascade,
  author_id uuid not null default auth.uid() references bible.profiles (id) on delete cascade,
  author_name text not null check (char_length(author_name) between 1 and 120),
  content text not null check (char_length(content) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index comments_post_idx on bible.comments (post_id, created_at);

alter table bible.comments enable row level security;

create policy "Members read comments"
  on bible.comments for select to authenticated using (true);
create policy "Members comment as themselves"
  on bible.comments for insert to authenticated with check (author_id = (select auth.uid()));
create policy "Comment or post authors delete comments"
  on bible.comments for delete to authenticated
  using (
    author_id = (select auth.uid())
    or exists (select 1 from bible.posts p where p.id = post_id and p.author_id = (select auth.uid()))
  );

-- Comment counts and the "new comment on your post" notification.
create or replace function bible.on_comment_change()
returns trigger
language plpgsql
security definer
set search_path = bible
as $$
declare
  post_author uuid;
begin
  if tg_op = 'INSERT' then
    update bible.posts set comments_count = comments_count + 1
     where id = new.post_id
    returning author_id into post_author;
    if post_author is not null and post_author <> new.author_id then
      insert into bible.notifications (user_id, type, actor_id, actor_name, post_id, excerpt)
      values (post_author, 'comment', new.author_id, new.author_name, new.post_id, left(new.content, 140));
    end if;
    return new;
  else
    update bible.posts set comments_count = greatest(comments_count - 1, 0) where id = old.post_id;
    return old;
  end if;
end;
$$;

create trigger on_comment_change
  after insert or delete on bible.comments
  for each row execute function bible.on_comment_change();

-- Counts a view of a post.
create or replace function bible.record_post_view(p_post_id uuid)
returns void
language sql
security definer
set search_path = bible
as $$
  update bible.posts set views = views + 1 where id = p_post_id and status = 'published';
$$;
revoke execute on function bible.record_post_view(uuid) from public, anon;
grant execute on function bible.record_post_view(uuid) to authenticated;

-- ------------------------------------------------------------------ chat

create table bible.messages (
  id uuid primary key default gen_random_uuid(),
  room_id text not null check (room_id in ('general', 'prayer', 'bible-study', 'testimonies')),
  sender_id uuid not null default auth.uid() references bible.profiles (id) on delete cascade,
  sender_name text not null check (char_length(sender_name) between 1 and 120),
  content text not null check (char_length(content) between 1 and 1000),
  moderation_status text not null default 'approved' check (moderation_status in ('approved', 'flagged')),
  requires_review boolean not null default false,
  created_at timestamptz not null default now()
);
create index messages_room_idx on bible.messages (room_id, created_at desc);

alter table bible.messages enable row level security;

create policy "Members read messages"
  on bible.messages for select to authenticated using (true);
create policy "Members send as themselves"
  on bible.messages for insert to authenticated with check (sender_id = (select auth.uid()));
create policy "Senders delete their messages"
  on bible.messages for delete to authenticated using (sender_id = (select auth.uid()));

create or replace function bible.guard_message_insert()
returns trigger
language plpgsql
as $$
begin
  if bible.is_member_request() then
    new.created_at := now();
  end if;
  return new;
end;
$$;

create trigger guard_message_insert
  before insert on bible.messages
  for each row execute function bible.guard_message_insert();

-- Rooms a member wants to be notified about.
create table bible.room_subscriptions (
  user_id uuid not null default auth.uid() references bible.profiles (id) on delete cascade,
  room_id text not null check (room_id in ('general', 'prayer', 'bible-study', 'testimonies')),
  created_at timestamptz not null default now(),
  primary key (user_id, room_id)
);

alter table bible.room_subscriptions enable row level security;

create policy "Members manage their room notifications"
  on bible.room_subscriptions for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- "New messages in a room" notifications: one unread notification per member
-- and room, updated with the latest message and a running count.
create or replace function bible.on_message_insert()
returns trigger
language plpgsql
security definer
set search_path = bible
as $$
begin
  insert into bible.notifications (user_id, type, actor_id, actor_name, room_id, excerpt)
  select s.user_id, 'message', new.sender_id, new.sender_name, new.room_id, left(new.content, 140)
    from bible.room_subscriptions s
   where s.room_id = new.room_id and s.user_id <> new.sender_id
  on conflict (user_id, room_id) where type = 'message' and not read
  do update set count = bible.notifications.count + 1,
                actor_id = excluded.actor_id,
                actor_name = excluded.actor_name,
                excerpt = excluded.excerpt,
                updated_at = now();
  return new;
end;
$$;

create trigger on_message_insert
  after insert on bible.messages
  for each row execute function bible.on_message_insert();

-- --------------------------------------------------------------- reports

create table bible.reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null default auth.uid() references bible.profiles (id) on delete cascade,
  content_path text not null check (char_length(content_path) between 1 and 300),
  author_id uuid,
  reason text not null check (char_length(reason) between 1 and 500),
  excerpt text check (excerpt is null or char_length(excerpt) <= 301),
  status text not null default 'open',
  created_at timestamptz not null default now()
);
comment on table bible.reports is 'Content reported by members. Review in the dashboard.';

alter table bible.reports enable row level security;

create policy "Members file reports as themselves"
  on bible.reports for insert to authenticated with check (reporter_id = (select auth.uid()));
-- No select policy: only the admin (dashboard) can read reports.

-- ------------------------------------------------------- progress sync

create table bible.progress (
  user_id uuid primary key default auth.uid() references bible.profiles (id) on delete cascade,
  data jsonb not null check (octet_length(data::text) < 500000),
  updated_at timestamptz not null default now()
);
comment on table bible.progress is
  'Each member''s reading progress, saved verses, bookmarks, blocked people and settings, synced between their devices.';

alter table bible.progress enable row level security;

create policy "Members manage their own progress"
  on bible.progress for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- ------------------------------------------------------ account deletion

-- Deletes the signed-in member's Faith Mission data (profile, posts,
-- comments, messages, follows, progress, notifications). The sign-in account
-- itself is deleted only if it was created by Faith Mission, so a person who
-- also uses another app on this Supabase project keeps that account.
create or replace function bible.delete_account()
returns void
language plpgsql
security definer
set search_path = bible, auth
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'Not signed in' using errcode = '42501';
  end if;
  delete from bible.profiles where id = uid;
  delete from auth.users
   where id = uid and raw_user_meta_data ->> 'app' = 'faith_mission';
end;
$$;
revoke execute on function bible.delete_account() from public, anon;
grant execute on function bible.delete_account() to authenticated;

-- ------------------------------------------------------------ API access

-- Let the Supabase API reach the `bible` schema. Row-level security above
-- still decides what each member can see and change. (Also add `bible` under
-- Project Settings > Data API > Exposed schemas.)
grant usage on schema bible to anon, authenticated, service_role;
grant select, insert, update, delete on all tables in schema bible to authenticated, service_role;
grant execute on all functions in schema bible to authenticated, service_role;
grant usage, select on all sequences in schema bible to authenticated, service_role;

-- Re-apply the narrower rules for notifications and functions.
revoke insert, update on bible.notifications from anon, authenticated;
grant update (read) on bible.notifications to authenticated;
revoke execute on function bible.delete_account() from public, anon;
revoke execute on function bible.record_post_view(uuid) from public, anon;

-- -------------------------------------------------------------- realtime

alter publication supabase_realtime add table
  bible.profiles, bible.follows, bible.posts, bible.post_likes,
  bible.comments, bible.messages, bible.notifications, bible.progress,
  bible.room_subscriptions;
