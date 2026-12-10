-- Database tests: run with `supabase test db`.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = bible, extensions, public;
select plan(51);

-- Test members ------------------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data, aud, role)
values
  ('00000000-0000-0000-0000-00000000000a', 'ruth@example.com', '{"display_name":"Ruth","app":"faith_mission"}', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-00000000000b', 'paul@example.com', '{"display_name":"Paul","app":"faith_mission"}', 'authenticated', 'authenticated'),
  ('00000000-0000-0000-0000-00000000000c', 'naomi@example.com', '{}', 'authenticated', 'authenticated'),
  -- someone who only signed up through the other app on this project
  ('00000000-0000-0000-0000-00000000000d', 'other@example.com', '{}', 'authenticated', 'authenticated');

create function pg_temp.act_as(uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  set local role authenticated;
$$;
create function pg_temp.as_admin() returns void language sql as $$
  reset role;
$$;

-- Shared project ----------------------------------------------------------
select is((select count(*)::int from information_schema.tables
            where table_schema = 'public' and table_name in ('profiles', 'posts', 'messages', 'notifications', 'follows')),
  0, 'nothing is created in the shared public schema');
select is((select count(*)::int from profiles where id::text like '00000000-0000-0000-0000-00000000000%'), 0,
  'signing up to another app on the project creates no Faith Mission profile');

-- Profiles (the app creates them on first sign-in) -------------------------
select pg_temp.act_as('00000000-0000-0000-0000-00000000000a');
select lives_ok($$ insert into profiles (id, display_name, role, followers_count, can_post_on_blog)
                   values ('00000000-0000-0000-0000-00000000000a', 'Ruth', 'bishop', 5000, true) $$,
  'a member creates their own profile');
select is((select array[role, followers_count::text, can_post_on_blog::text] from profiles
            where id = '00000000-0000-0000-0000-00000000000a'),
  array['believer', '0', 'false'], 'it always starts as a Believer with nothing unlocked');
select throws_ok($$ insert into profiles (id, display_name) values ('00000000-0000-0000-0000-00000000000b', 'Fake Paul') $$,
  '42501', null, 'nobody can create a profile for someone else');
select pg_temp.act_as('00000000-0000-0000-0000-00000000000b');
insert into profiles (id, display_name) values ('00000000-0000-0000-0000-00000000000b', 'Paul');
select pg_temp.act_as('00000000-0000-0000-0000-00000000000c');
insert into profiles (id, display_name) values ('00000000-0000-0000-0000-00000000000c', 'naomi');
select pg_temp.act_as('00000000-0000-0000-0000-00000000000d');
insert into profiles (id, display_name) values ('00000000-0000-0000-0000-00000000000d', 'Other');
select pg_temp.as_admin();
select ok(not exists (select 1 from information_schema.columns where table_name = 'profiles' and column_name = 'email'),
  'profiles never hold the email');

select pg_temp.act_as('00000000-0000-0000-0000-00000000000a');
select lives_ok($$ update profiles set display_name = 'Ruth M', bio = 'From Moab', role = 'preacher'
                   where id = '00000000-0000-0000-0000-00000000000a' $$,
  'members edit their name, bio and reading role');
select throws_ok($$ update profiles set role = 'bishop' where id = '00000000-0000-0000-0000-00000000000a' $$,
  '42501', null, 'members cannot make themselves Bishop');
select throws_ok($$ update profiles set followers_count = 5000 where id = '00000000-0000-0000-0000-00000000000a' $$,
  '42501', null, 'members cannot set their follower count');
select throws_ok($$ update profiles set has_paid_to_skip_ladder = true where id = '00000000-0000-0000-0000-00000000000a' $$,
  '42501', null, 'members cannot mark themselves as paid');
update profiles set bio = 'hacked' where id = '00000000-0000-0000-0000-00000000000b';
select is((select bio from profiles where id = '00000000-0000-0000-0000-00000000000b'), null,
  'members cannot edit someone else''s profile');

-- Following --------------------------------------------------------------
select lives_ok($$ insert into follows (follower_id, followee_id)
                   values ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000b') $$,
  'Ruth follows Paul');
select pg_temp.as_admin();
select is((select followers_count from profiles where id = '00000000-0000-0000-0000-00000000000b'), 1,
  'the follower count goes up by one');
select is((select count(*)::int from notifications where user_id = '00000000-0000-0000-0000-00000000000b' and type = 'follow'), 1,
  'Paul is notified of the new follower');
select is((select actor_name from notifications where user_id = '00000000-0000-0000-0000-00000000000b' and type = 'follow'), 'Ruth M',
  'the notification names the follower');

select pg_temp.act_as('00000000-0000-0000-0000-00000000000a');
select throws_ok($$ insert into follows (follower_id, followee_id)
                    values ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000b') $$,
  '23505', null, 'cannot follow the same person twice');
select throws_ok($$ insert into follows (follower_id, followee_id)
                    values ('00000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-00000000000b') $$,
  '42501', null, 'cannot follow on someone else''s behalf');
select throws_ok($$ insert into follows (follower_id, followee_id)
                    values ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a') $$,
  '23514', null, 'cannot follow yourself');
select lives_ok($$ delete from follows where follower_id = '00000000-0000-0000-0000-00000000000a' $$, 'Ruth unfollows Paul');
select pg_temp.as_admin();
select is((select followers_count from profiles where id = '00000000-0000-0000-0000-00000000000b'), 0,
  'the follower count goes back down');

-- Automatic Bishop at 1,000 followers
update profiles set followers_count = 999 where id = '00000000-0000-0000-0000-00000000000b';
select pg_temp.act_as('00000000-0000-0000-0000-00000000000c');
insert into follows (follower_id, followee_id)
values ('00000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-00000000000b');
select pg_temp.as_admin();
select is((select role from profiles where id = '00000000-0000-0000-0000-00000000000b'), 'bishop',
  'the 1,000th follower makes Paul a Bishop');

-- Blog ----------------------------------------------------------------------
select pg_temp.act_as('00000000-0000-0000-0000-00000000000a');
select throws_ok($$ insert into posts (author_name, title, content, category)
                    values ('Ruth', 'Hello', 'Grace', 'devotionals') $$,
  '42501', null, 'a Believer cannot publish');
select pg_temp.act_as('00000000-0000-0000-0000-00000000000b');
select lives_ok($$ insert into posts (id, author_name, title, content, category, likes_count, views)
                   values ('00000000-0000-0000-0000-0000000000f1', 'Paul', 'Grace', 'By grace are ye saved.', 'devotionals', 999, 999) $$,
  'a Bishop publishes');
select pg_temp.as_admin();
select is((select likes_count + views from posts where id = '00000000-0000-0000-0000-0000000000f1'), 0,
  'counters cannot be set when publishing');

select pg_temp.act_as('00000000-0000-0000-0000-00000000000a');
select throws_ok($$ insert into posts (author_id, author_name, title, content, category)
                    values ('00000000-0000-0000-0000-00000000000b', 'Paul', 'Fake', 'Fake', 'devotionals') $$,
  '42501', null, 'cannot publish as someone else');
update posts set title = 'Hacked' where id = '00000000-0000-0000-0000-0000000000f1';
select is((select title from posts where id = '00000000-0000-0000-0000-0000000000f1'), 'Grace',
  'cannot edit someone else''s post');
select lives_ok($$ insert into post_likes (post_id) values ('00000000-0000-0000-0000-0000000000f1') $$, 'Ruth likes the post');
select throws_ok($$ insert into post_likes (post_id) values ('00000000-0000-0000-0000-0000000000f1') $$,
  '23505', null, 'cannot like twice');
select lives_ok($$ insert into comments (post_id, author_name, content)
                   values ('00000000-0000-0000-0000-0000000000f1', 'Ruth M', 'Amen!') $$, 'Ruth comments');
select lives_ok($$ select record_post_view('00000000-0000-0000-0000-0000000000f1') $$, 'a view is counted');
select pg_temp.as_admin();
select is((select array[likes_count, comments_count, views] from posts where id = '00000000-0000-0000-0000-0000000000f1'),
  array[1, 1, 1], 'likes, comments and views are counted by the database');
select is((select excerpt from notifications where user_id = '00000000-0000-0000-0000-00000000000b' and type = 'comment'), 'Amen!',
  'the post author is notified of the comment');

select pg_temp.act_as('00000000-0000-0000-0000-00000000000b');
select lives_ok($$ insert into comments (post_id, author_name, content)
                   values ('00000000-0000-0000-0000-0000000000f1', 'Paul', 'Thank you') $$, 'Paul replies');
select pg_temp.as_admin();
select is((select count(*)::int from notifications where user_id = '00000000-0000-0000-0000-00000000000b' and type = 'comment'), 1,
  'no notification for commenting on your own post');

-- Chat ----------------------------------------------------------------------
select pg_temp.act_as('00000000-0000-0000-0000-00000000000a');
select lives_ok($$ insert into room_subscriptions (room_id) values ('prayer') $$, 'Ruth turns on Prayer Requests notifications');
select pg_temp.act_as('00000000-0000-0000-0000-00000000000b');
select lives_ok($$ insert into messages (room_id, sender_name, content) values ('prayer', 'Paul', 'Pray for Corinth') $$,
  'Paul sends a message');
insert into messages (room_id, sender_name, content) values ('prayer', 'Paul', 'And for Ephesus');
insert into messages (room_id, sender_name, content) values ('general', 'Paul', 'Hello all');
select throws_ok($$ insert into messages (room_id, sender_id, sender_name, content)
                    values ('general', '00000000-0000-0000-0000-00000000000a', 'Ruth', 'Fake') $$,
  '42501', null, 'cannot send as someone else');
select throws_ok($$ insert into messages (room_id, sender_name, content) values ('secret', 'Paul', 'x') $$,
  '23514', null, 'only the four rooms exist');
select pg_temp.as_admin();
select is((select array[count, 0] from notifications where user_id = '00000000-0000-0000-0000-00000000000a' and type = 'message'),
  array[2, 0], 'Ruth gets one grouped notification for two Prayer Requests messages, none for General');
select is((select excerpt from notifications where user_id = '00000000-0000-0000-0000-00000000000a' and type = 'message'),
  'And for Ephesus', 'the grouped notification shows the latest message');

-- Notifications ---------------------------------------------------------------
select pg_temp.act_as('00000000-0000-0000-0000-00000000000a');
select is((select count(*)::int from notifications), 1, 'members only see their own notifications');
select lives_ok($$ update notifications set read = true where user_id = '00000000-0000-0000-0000-00000000000a' $$,
  'members mark notifications read');
select throws_ok($$ update notifications set excerpt = 'x' $$, '42501', null, 'members can only change the read flag');
select throws_ok($$ insert into notifications (user_id, type) values ('00000000-0000-0000-0000-00000000000b', 'follow') $$,
  '42501', null, 'members cannot create notifications');

-- Reports and progress ----------------------------------------------------------
select lives_ok($$ insert into reports (content_path, reason) values ('messages/x', 'Spam') $$, 'members file reports');
select is((select count(*)::int from reports), 0, 'members cannot read reports');
select lives_ok($$ insert into progress (data) values ('{"journey":{"consecutiveDays":3}}') $$, 'members save their progress');
select pg_temp.act_as('00000000-0000-0000-0000-00000000000b');
select is((select count(*)::int from progress), 0, 'nobody else can read it');

-- Account deletion ----------------------------------------------------------------
select pg_temp.act_as('00000000-0000-0000-0000-00000000000d');
select lives_ok($$ select delete_account() $$, 'a member deletes their Faith Mission account');
select pg_temp.as_admin();
select ok(not exists (select 1 from profiles where id = '00000000-0000-0000-0000-00000000000d')
          and exists (select 1 from auth.users where id = '00000000-0000-0000-0000-00000000000d'),
  'their Faith Mission data is gone, but a sign-in made by the other app is kept');
select pg_temp.act_as('00000000-0000-0000-0000-00000000000a');
select delete_account();
select pg_temp.as_admin();
select ok(not exists (select 1 from auth.users where id = '00000000-0000-0000-0000-00000000000a')
          and not exists (select 1 from posts where author_id = '00000000-0000-0000-0000-00000000000a'),
  'a sign-in created by Faith Mission is deleted with everything linked to it');

select * from finish();
rollback;
