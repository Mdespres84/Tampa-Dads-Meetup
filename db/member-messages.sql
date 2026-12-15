-- Member messages (dad-to-dad direct messages). Applied as Supabase migration member_messages.
--
-- Privacy model, same as Workout Buddies and Mentor Dads:
--   * every dm_ table has RLS on, no policies and no grants to anon/authenticated;
--   * the page only talks to dm_* security-definer functions, which check auth.uid();
--   * a conversation is readable only by its two members. Admins never get a read path to
--     a conversation. When a member reports one, the report keeps a copy of the last 30
--     messages, and admins read only that copy (dm_admin_reports).
--   * other members only ever see first name + last initial. Never email, phone or address.
-- Blocks reuse wb_blocks, so a block in Messages also blocks in Workout Buddies (and the other way).
-- Phone alerts reuse the Workout Buddies push outbox (wb_outbox -> wb-push), $0. The alert never
-- shows message text, only "New message from <first name> <initial>.".

-- ---------- tables ----------
create table public.dm_settings (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  open_to_new boolean not null default true,   -- listed under "New dads" and open to first messages
  push boolean not null default true,          -- phone alerts for new messages (needs alerts turned on)
  updated_at timestamptz not null default now()
);

create table public.dm_threads (
  id uuid primary key default gen_random_uuid(),
  a uuid not null references public.profiles(id) on delete cascade,
  b uuid not null references public.profiles(id) on delete cascade,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  last_at timestamptz not null default now(),
  check (a < b)
);
create unique index dm_threads_pair on public.dm_threads(a, b);
create index dm_threads_b on public.dm_threads(b);
create index dm_threads_by on public.dm_threads(created_by, created_at);

-- per member, per conversation: what they have read and what they cleared from their inbox
create table public.dm_members (
  thread_id uuid not null references public.dm_threads(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  read_id bigint not null default 0,
  hidden_id bigint not null default 0,
  muted boolean not null default false,
  primary key (thread_id, user_id)
);
create index dm_members_user on public.dm_members(user_id);

create table public.dm_messages (
  id bigint generated always as identity primary key,
  thread_id uuid not null references public.dm_threads(id) on delete cascade,
  sender uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index dm_messages_thread on public.dm_messages(thread_id, id);
create index dm_messages_sender on public.dm_messages(sender, created_at);

create table public.dm_reports (
  id bigint generated always as identity primary key,
  reporter uuid references public.profiles(id) on delete set null,
  reported uuid references public.profiles(id) on delete set null,
  reporter_name text,
  reported_name text,
  thread_id uuid references public.dm_threads(id) on delete set null,
  reason smallint not null check (reason between 0 and 4),
  note text check (char_length(note) <= 300),
  snapshot jsonb not null default '[]',        -- last 30 messages at the time of the report
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  outcome text check (outcome in ('dismissed', 'stopped')),
  admin_note text check (char_length(admin_note) <= 300)
);
create index dm_reports_open on public.dm_reports(created_at) where resolved_at is null;
create index dm_reports_reporter on public.dm_reports(reporter, created_at);

-- members whose messaging is switched off by an admin after a report
create table public.dm_bans (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  report_id bigint references public.dm_reports(id) on delete set null,
  created_at timestamptz not null default now()
);

alter table public.dm_settings enable row level security;
alter table public.dm_threads enable row level security;
alter table public.dm_members enable row level security;
alter table public.dm_messages enable row level security;
alter table public.dm_reports enable row level security;
alter table public.dm_bans enable row level security;
revoke all on public.dm_settings, public.dm_threads, public.dm_members, public.dm_messages, public.dm_reports, public.dm_bans
  from public, anon, authenticated;

-- email alerts to admins (Resend, once the key is added) can now carry message reports too
alter table public.td_alerts drop constraint td_alerts_kind_check;
alter table public.td_alerts add constraint td_alerts_kind_check
  check (kind in ('member', 'mentor_request', 'mentor_application', 'mentor_report', 'message_report'));

-- ---------- helpers (internal, no grants) ----------
create function public.dm_uid() returns uuid language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null or not exists (select 1 from public.profiles where id = auth.uid()) then
    raise exception 'members only' using errcode = '42501'; end if;
  return auth.uid();
end $$;

-- "Marcus T." from whatever name they joined with. Never more than first name + last initial.
create function public.dm_name(p_user uuid) returns text language sql stable security definer set search_path = public as $$
  select coalesce((
    select case when array_length(w, 1) >= 2
                then initcap(w[1]) || ' ' || upper(left(w[array_length(w, 1)], 1)) || '.'
                else initcap(w[1]) end
    from (select regexp_split_to_array(btrim(regexp_replace(coalesce(display_name, ''), '[^[:alpha:][:space:]''-]', ' ', 'g')), '\s+') w
          from public.profiles where id = p_user) x
    where coalesce(w[1], '') <> ''), 'A dad')
$$;

create function public.dm_member_ok(p_user uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles p join auth.users u on u.id = p.id
                 where p.id = p_user and u.email_confirmed_at is not null and u.deleted_at is null)
$$;

create function public.dm_other(p_thread uuid, p_me uuid) returns uuid language sql stable security definer set search_path = public as $$
  select case when a = p_me then b when b = p_me then a end from public.dm_threads where id = p_thread
$$;

-- the other member hasn't written back yet in this conversation
create function public.dm_waiting(p_thread uuid, p_me uuid) returns boolean language sql stable security definer set search_path = public as $$
  select not exists (select 1 from public.dm_messages where thread_id = p_thread and sender <> p_me)
$$;

-- why p_me can't start (or keep) a conversation with p_other, or null when they can.
-- 'blocked' is shown the same way whoever blocked whom, so nobody learns they were blocked.
create function public.dm_why_not(p_me uuid, p_other uuid, p_thread uuid) returns text language plpgsql stable security definer set search_path = public as $$
begin
  if p_other is null or p_other = p_me or not public.dm_member_ok(p_other) then return 'not_found'; end if;
  if exists (select 1 from public.dm_bans where user_id = p_me) then return 'paused'; end if;
  if public.wb_blocked(p_me, p_other) then return 'not_available'; end if;
  if p_thread is null and not public.is_admin()
     and exists (select 1 from public.dm_settings where user_id = p_other and not open_to_new) then return 'closed'; end if;
  return null;
end $$;

-- clean message text: no control characters except new lines, at most 3 blank lines in a row
create function public.dm_clean(p text) returns text language sql immutable set search_path = public as $$
  select btrim(regexp_replace(regexp_replace(regexp_replace(coalesce(p, ''), E'\r\n?', E'\n', 'g'),
         E'[\\x01-\\x09\\x0b-\\x1f\\x7f]', ' ', 'g'), E'\n{4,}', E'\n\n\n', 'g'))
$$;

create function public.dm_has_link(p text) returns boolean language sql immutable set search_path = public as $$
  select coalesce(p, '') ~* '(https?://|www\.|\m[a-z0-9-]+\.(com|net|org|io|co|ly|me|app|link|xyz|info|biz|gg|tv|us)\M)'
$$;

-- queue a phone alert for a new message. One per conversation per 10 minutes, nothing between
-- 10 PM and 5:30 AM Eastern (it waits until morning), never the message text.
create function public.dm_notify(p_to uuid, p_from uuid, p_thread uuid) returns void language plpgsql security definer set search_path = public as $$
declare h int := extract(hour from (now() at time zone 'America/New_York')); sa timestamptz := now(); k text;
begin
  if not exists (select 1 from public.wb_push_subs where user_id = p_to) then return; end if;
  if exists (select 1 from public.dm_settings where user_id = p_to and not push) then return; end if;
  if exists (select 1 from public.dm_members where thread_id = p_thread and user_id = p_to and muted) then return; end if;
  if (select count(*) from public.wb_outbox where user_id = p_to and created_at > now() - interval '1 day') >= 25 then return; end if;
  k := 'dm:' || p_thread || ':' || p_to || ':' || floor(extract(epoch from now()) / 600)::bigint;
  insert into public.wb_sent (key) values (k) on conflict do nothing;
  if not found then return; end if;
  if h >= 22 or h < 5 then
    sa := ((public.wb_today() + case when h >= 22 then 1 else 0 end) + time '05:30') at time zone 'America/New_York';
  end if;
  insert into public.wb_outbox (user_id, title, body, url, send_after)
  values (p_to, 'New message', 'From ' || rtrim(public.dm_name(p_from), '.') || '. Open Messages to read it.', '/messages/?t=' || p_thread, sa);
end $$;

-- ---------- reads ----------
create function public.dm_unread() returns int language sql stable security definer set search_path = public as $$
  select coalesce(sum((select count(*) from public.dm_messages m
                       where m.thread_id = dm.thread_id and m.id > greatest(dm.read_id, dm.hidden_id) and m.sender <> dm.user_id)), 0)::int
  from public.dm_members dm
  where dm.user_id = auth.uid()
    and not exists (select 1 from public.dm_threads t where t.id = dm.thread_id
                    and public.wb_blocked(t.a, t.b))
$$;

create function public.dm_state() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare uid uuid := public.dm_uid(); adm boolean := public.is_admin(); st public.dm_settings;
begin
  select * into st from public.dm_settings where user_id = uid;
  return jsonb_build_object(
    'me', jsonb_build_object('id', uid, 'name', public.dm_name(uid), 'admin', adm,
      'paused', exists (select 1 from public.dm_bans where user_id = uid),
      'open_to_new', coalesce(st.open_to_new, true), 'push', coalesce(st.push, true),
      'devices', (select count(*) from public.wb_push_subs where user_id = uid),
      'vapid', (select decrypted_secret from vault.decrypted_secrets where name = 'wb_vapid_public')),
    'unread', public.dm_unread(),
    'threads', (select coalesce(jsonb_agg(x.j order by x.at desc), '[]') from (
      select t.last_at at, jsonb_build_object(
          'id', t.id,
          'other', jsonb_build_object('id', o.id, 'name', public.dm_name(o.id),
                     'new', o.created_at > now() - interval '30 days', 'admin', o.is_admin),
          'last', (select jsonb_build_object('id', m.id, 'mine', m.sender = uid, 'text', left(m.body, 90), 'at', m.created_at)
                   from public.dm_messages m where m.thread_id = t.id order by m.id desc limit 1),
          'unread', (select count(*) from public.dm_messages m where m.thread_id = t.id and m.sender <> uid
                     and m.id > greatest(me.read_id, me.hidden_id)),
          'waiting', public.dm_waiting(t.id, uid),
          'muted', me.muted,
          'blocked_by_me', exists (select 1 from public.wb_blocks where blocker = uid and blocked = o.id),
          'can_send', public.dm_why_not(uid, o.id, t.id) is null) j
      from public.dm_members me
      join public.dm_threads t on t.id = me.thread_id
      join public.profiles o on o.id = case when t.a = uid then t.b else t.a end
      where me.user_id = uid
        and exists (select 1 from public.dm_messages m where m.thread_id = t.id and m.id > me.hidden_id)
      order by t.last_at desc limit 100) x),
    -- dads who joined in the last 30 days and are open to messages. Name and join date only.
    'newcomers', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'name', public.dm_name(p.id), 'joined', p.created_at,
          'thread', (select t.id from public.dm_threads t where t.a = least(uid, p.id) and t.b = greatest(uid, p.id)))
          order by p.created_at desc), '[]')
        from (select p.* from public.profiles p join auth.users u on u.id = p.id
              where p.id <> uid and u.email_confirmed_at is not null and u.deleted_at is null
                and p.created_at > now() - interval '30 days'
                and not exists (select 1 from public.dm_settings s where s.user_id = p.id and not s.open_to_new)
                and not exists (select 1 from public.dm_bans b where b.user_id = p.id)
                and not public.wb_blocked(uid, p.id)
              order by p.created_at desc limit 30) p));
end $$;

-- one conversation: the newest 40 messages (or 40 before p_before). Marks it read.
create function public.dm_thread(p_thread uuid, p_before bigint default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.dm_uid(); me public.dm_members; o uuid; why text; top bigint; res jsonb;
begin
  select * into me from public.dm_members where thread_id = p_thread and user_id = uid;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  o := public.dm_other(p_thread, uid);
  why := public.dm_why_not(uid, o, p_thread);
  select max(id) into top from public.dm_messages where thread_id = p_thread;
  if p_before is null and coalesce(top, 0) > me.read_id then
    update public.dm_members set read_id = top where thread_id = p_thread and user_id = uid;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'mine', m.sender = uid, 'text', m.body, 'at', m.created_at) order by m.id), '[]')
    into res
    from (select * from public.dm_messages where thread_id = p_thread and id > me.hidden_id and (p_before is null or id < p_before)
          order by id desc limit 40) m;
  return jsonb_build_object(
    'id', p_thread,
    'other', (select jsonb_build_object('id', p.id, 'name', public.dm_name(p.id), 'new', p.created_at > now() - interval '30 days',
                'admin', p.is_admin, 'since', p.created_at) from public.profiles p where p.id = o),
    'their_read', (select read_id from public.dm_members where thread_id = p_thread and user_id = o),
    'messages', res,
    'more', exists (select 1 from public.dm_messages where thread_id = p_thread and id > me.hidden_id
                    and id < coalesce((res -> 0 ->> 'id')::bigint, 0)),
    'waiting', public.dm_waiting(p_thread, uid),
    'muted', me.muted,
    'blocked_by_me', exists (select 1 from public.wb_blocks where blocker = uid and blocked = o),
    'why_not', why,
    'unread', public.dm_unread());
end $$;

-- open a conversation with a member from their card: the existing one, or a blank one to start
create function public.dm_open(p_user uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.dm_uid(); tid uuid; why text;
begin
  select id into tid from public.dm_threads where a = least(uid, p_user) and b = greatest(uid, p_user);
  if tid is not null and exists (select 1 from public.dm_members where thread_id = tid and user_id = uid) then
    return public.dm_thread(tid);
  end if;
  why := public.dm_why_not(uid, p_user, null);
  if why = 'not_found' then raise exception 'not found' using errcode = 'P0002'; end if;
  return jsonb_build_object('id', null,
    'other', (select jsonb_build_object('id', p.id, 'name', public.dm_name(p.id), 'new', p.created_at > now() - interval '30 days',
                'admin', p.is_admin, 'since', p.created_at) from public.profiles p where p.id = p_user),
    'messages', '[]'::jsonb, 'more', false, 'waiting', true, 'muted', false,
    'blocked_by_me', exists (select 1 from public.wb_blocks where blocker = uid and blocked = p_user),
    'why_not', why, 'unread', public.dm_unread());
end $$;

-- ---------- actions ----------
-- send to an existing conversation (p_thread) or start one with a member (p_to)
create function public.dm_send(p_thread uuid, p_to uuid, p_body text) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.dm_uid(); adm boolean := public.is_admin(); tid uuid := p_thread; o uuid; why text; txt text; mid bigint;
begin
  txt := public.dm_clean(p_body);
  if char_length(txt) = 0 then raise exception 'empty' using errcode = '22023'; end if;
  if char_length(txt) > 1000 then raise exception 'too long' using errcode = '22023'; end if;

  if tid is not null then
    if not exists (select 1 from public.dm_members where thread_id = tid and user_id = uid) then
      raise exception 'not found' using errcode = 'P0002'; end if;
    o := public.dm_other(tid, uid);
  else
    o := p_to;
    select id into tid from public.dm_threads where a = least(uid, o) and b = greatest(uid, o);
  end if;

  why := public.dm_why_not(uid, o, tid);
  if why is not null then raise exception '%', why using errcode = '42501'; end if;

  -- flood limits
  if (select count(*) from public.dm_messages where sender = uid and created_at > now() - interval '10 minutes') >= 30 then
    raise exception 'slow_down' using errcode = '54000'; end if;
  if tid is null and (select count(*) from public.dm_threads where created_by = uid and created_at > now() - interval '1 day')
                     >= (case when adm then 40 else 8 end) then
    raise exception 'daily_limit' using errcode = '54000'; end if;
  -- same text pasted into 4+ different conversations in an hour looks like spam (admins can welcome in bulk)
  if not adm and (select count(distinct thread_id) from public.dm_messages
                  where sender = uid and body = txt and created_at > now() - interval '1 hour'
                    and thread_id is distinct from tid) >= 3 then
    raise exception 'copy_paste' using errcode = '54000'; end if;

  -- until they write back: 2 messages at most, and no links
  if tid is null or public.dm_waiting(tid, uid) then
    if tid is not null and (select count(*) from public.dm_messages where thread_id = tid and sender = uid) >= 2 then
      raise exception 'wait_reply' using errcode = '54000'; end if;
    if public.dm_has_link(txt) then raise exception 'no_links_yet' using errcode = '22023'; end if;
  end if;

  if tid is null then
    insert into public.dm_threads (a, b, created_by) values (least(uid, o), greatest(uid, o), uid)
    on conflict (a, b) do update set last_at = public.dm_threads.last_at returning id into tid;
  end if;
  insert into public.dm_members (thread_id, user_id) values (tid, uid), (tid, o) on conflict do nothing;

  insert into public.dm_messages (thread_id, sender, body) values (tid, uid, txt) returning id into mid;
  update public.dm_threads set last_at = now() where id = tid;
  update public.dm_members set read_id = mid where thread_id = tid and user_id = uid;
  perform public.dm_notify(o, uid, tid);
  return public.dm_thread(tid);
end $$;

-- clear a conversation from your own inbox (the other member keeps their copy). It comes back if they write again.
create function public.dm_hide(p_thread uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.dm_uid(); top bigint;
begin
  select coalesce(max(id), 0) into top from public.dm_messages where thread_id = p_thread;
  update public.dm_members set hidden_id = top, read_id = greatest(read_id, top) where thread_id = p_thread and user_id = uid;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  return public.dm_state();
end $$;

create function public.dm_mute(p_thread uuid, p_on boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.dm_uid();
begin
  update public.dm_members set muted = coalesce(p_on, false) where thread_id = p_thread and user_id = uid;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  return public.dm_thread(p_thread);
end $$;

-- block: shared with Workout Buddies. Also takes you out of a crew you share with them.
create function public.dm_block(p_user uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.dm_uid(); cid uuid;
begin
  if p_user is null or p_user = uid or not exists (select 1 from public.profiles where id = p_user) then
    raise exception 'not found' using errcode = 'P0002'; end if;
  insert into public.wb_blocks (blocker, blocked) values (uid, p_user) on conflict do nothing;
  cid := public.wb_crew_of(uid);
  if cid is not null and exists (select 1 from public.wb_members where crew_id = cid and user_id = p_user and status = 'active') then
    perform public.wb_drop_from_crew(uid);
  end if;
  delete from public.wb_members where user_id = p_user and status <> 'active' and crew_id = public.wb_crew_of(uid);
  delete from public.wb_members where user_id = uid and status <> 'active' and crew_id = public.wb_crew_of(p_user);
  return public.dm_state();
end $$;

create function public.dm_unblock(p_user uuid) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  delete from public.wb_blocks where blocker = public.dm_uid() and blocked = p_user;
  return public.dm_state();
end $$;

-- report a conversation. Keeps a copy of the last 30 messages for the admins, then (by default) blocks them.
create function public.dm_report(p_thread uuid, p_reason int, p_note text, p_block boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.dm_uid(); o uuid; rid bigint; snap jsonb; r record;
begin
  if not exists (select 1 from public.dm_members where thread_id = p_thread and user_id = uid) then
    raise exception 'not found' using errcode = 'P0002'; end if;
  if p_reason is null or p_reason not between 0 and 4 then raise exception 'bad reason' using errcode = '22023'; end if;
  if (select count(*) from public.dm_reports where reporter = uid and created_at > now() - interval '1 day') >= 5 then
    raise exception 'slow_down' using errcode = '54000'; end if;
  o := public.dm_other(p_thread, uid);
  select coalesce(jsonb_agg(jsonb_build_object('from', case when m.sender = uid then 'reporter' else 'reported' end,
           'text', m.body, 'at', m.created_at) order by m.id), '[]') into snap
    from (select * from public.dm_messages where thread_id = p_thread order by id desc limit 30) m;
  insert into public.dm_reports (reporter, reported, reporter_name, reported_name, thread_id, reason, note, snapshot)
  values (uid, o, public.dm_name(uid), public.dm_name(o), p_thread, p_reason,
          nullif(btrim(regexp_replace(left(coalesce(p_note, ''), 300), '[[:cntrl:]]', ' ', 'g')), ''), snap)
  returning id into rid;
  for r in select id from public.profiles where is_admin and id <> uid loop
    insert into public.wb_outbox (user_id, title, body, url) values (r.id, 'Message report', 'A member reported a conversation. Open the members dashboard to review it.', '/admin/#messages');
  end loop;
  perform public.td_alert_add('message_report', uid, 'A conversation was reported',
    'A member reported a conversation in Messages. Review it on the members dashboard: https://tampa-dads-meetup.tampadads.workers.dev/admin/#messages');
  if coalesce(p_block, true) then return public.dm_block(o); end if;
  return public.dm_state();
end $$;

create function public.dm_settings_save(p_open boolean, p_push boolean) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  insert into public.dm_settings (user_id, open_to_new, push) values (public.dm_uid(), coalesce(p_open, true), coalesce(p_push, true))
  on conflict (user_id) do update set open_to_new = excluded.open_to_new, push = excluded.push, updated_at = now();
  return public.dm_state();
end $$;

-- phone alerts from the Messages page: same free push devices as Workout Buddies
create function public.dm_save_push(p_endpoint text, p_p256dh text, p_auth text) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.dm_uid(); fresh boolean;
begin
  if coalesce(p_endpoint, '') !~ '^https://(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|[a-z0-9-]+\.notify\.windows\.com|web\.push\.apple\.com)/'
     or char_length(p_endpoint) > 1000
     or coalesce(p_p256dh, '') !~ '^[A-Za-z0-9_-]{80,100}={0,2}$'
     or coalesce(p_auth, '') !~ '^[A-Za-z0-9_-]{16,32}={0,2}$' then
    raise exception 'bad subscription' using errcode = '22023'; end if;
  fresh := not exists (select 1 from public.wb_push_subs where endpoint = p_endpoint and user_id = uid);
  insert into public.wb_push_subs (user_id, endpoint, p256dh, auth) values (uid, p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth, fails = 0, created_at = now();
  delete from public.wb_push_subs where user_id = uid and id not in (select id from public.wb_push_subs where user_id = uid order by created_at desc limit 5);
  insert into public.dm_settings (user_id, push) values (uid, true) on conflict (user_id) do update set push = true, updated_at = now();
  if fresh then
    insert into public.wb_outbox (user_id, title, body, url, send_after)
    values (uid, 'Message alerts are on', 'We''ll let you know when a dad writes to you. The message itself stays in the app.', '/messages/', now());
  end if;
  return public.dm_state();
end $$;

create function public.dm_drop_push(p_endpoint text) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  delete from public.wb_push_subs where user_id = public.dm_uid() and endpoint = p_endpoint;
  return public.dm_state();
end $$;

-- ---------- admins ----------
create function public.dm_admin_reports() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.dm_uid();
  if not public.is_admin() then raise exception 'admins only' using errcode = '42501'; end if;
  return jsonb_build_object(
    'open', (select count(*) from public.dm_reports where resolved_at is null),
    'conversations_this_week', (select count(*) from public.dm_threads where created_at > now() - interval '7 days'),
    'messages_this_week', (select count(*) from public.dm_messages where created_at > now() - interval '7 days'),
    'paused', (select count(*) from public.dm_bans),
    'reports', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'at', r.created_at, 'reason', r.reason, 'note', r.note,
          'reporter', r.reporter_name, 'reported', r.reported_name, 'reported_id', r.reported,
          'reported_paused', exists (select 1 from public.dm_bans b where b.user_id = r.reported),
          'reports_on_member', (select count(*) from public.dm_reports x where x.reported = r.reported),
          'snapshot', r.snapshot, 'resolved', r.resolved_at, 'outcome', r.outcome, 'admin_note', r.admin_note)
          order by r.resolved_at nulls first, r.created_at desc), '[]')
        from (select * from public.dm_reports order by resolved_at nulls first, created_at desc limit 50) r));
end $$;

-- p_action: 'dismiss' (no action), 'stop' (switch off their messages), 'restore' (switch them back on)
create function public.dm_admin_resolve(p_id bigint, p_action text, p_note text) returns jsonb language plpgsql security definer set search_path = public as $$
declare who uuid;
begin
  perform public.dm_uid();
  if not public.is_admin() then raise exception 'admins only' using errcode = '42501'; end if;
  if p_action not in ('dismiss', 'stop', 'restore') then raise exception 'bad action' using errcode = '22023'; end if;
  select reported into who from public.dm_reports where id = p_id;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  if p_action = 'restore' then
    delete from public.dm_bans where user_id = who;
  else
    update public.dm_reports set resolved_at = now(), outcome = case when p_action = 'stop' then 'stopped' else 'dismissed' end,
      admin_note = nullif(btrim(left(coalesce(p_note, ''), 300)), '')
    where id = p_id;
    if p_action = 'stop' and who is not null then
      insert into public.dm_bans (user_id, report_id) values (who, p_id) on conflict (user_id) do nothing;
    end if;
  end if;
  return public.dm_admin_reports();
end $$;

-- ---------- tidy (daily) ----------
-- conversations with no new message for 12 months go; closed reports go after 12 months
create function public.dm_tidy() returns void language plpgsql security definer set search_path = public as $$
begin
  delete from public.dm_threads where last_at < now() - interval '365 days';
  delete from public.dm_reports where resolved_at < now() - interval '365 days';
end $$;
select cron.schedule('dm-tidy', '17 8 * * *', 'select public.dm_tidy()');

-- ---------- grants: members get the API, nothing else ----------
do $$ declare f record; begin
  for f in select p.oid::regprocedure::text sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'dm\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', f.sig);
  end loop;
end $$;
grant execute on function public.dm_state(), public.dm_unread(), public.dm_thread(uuid, bigint), public.dm_open(uuid),
  public.dm_send(uuid, uuid, text), public.dm_hide(uuid), public.dm_mute(uuid, boolean), public.dm_block(uuid), public.dm_unblock(uuid),
  public.dm_report(uuid, int, text, boolean), public.dm_settings_save(boolean, boolean),
  public.dm_save_push(text, text, text), public.dm_drop_push(text),
  public.dm_admin_reports(), public.dm_admin_resolve(bigint, text, text) to authenticated;
