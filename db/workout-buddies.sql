-- Workout Buddies (real build). Applied as Supabase migrations wb_extensions + workout_buddies.
-- Privacy model: every wb_ table has RLS on, no policies and no grants to anon/authenticated.
-- The page talks only to wb_* security-definer functions, which check auth.uid() and only
-- ever return first name + last initial, part of town, workouts, times and goal.

-- ---------- tables ----------
create table public.wb_profiles (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  first_name text not null check (char_length(first_name) between 1 and 20),
  last_initial text not null default '' check (char_length(last_initial) <= 1),
  zone smallint not null check (zone between 0 and 7),
  types smallint[] not null check (cardinality(types) between 1 and 10 and types <@ array[0,1,2,3,4,5,6,7,8,9]::smallint[]),
  slots text[] not null check (cardinality(slots) between 1 and 6 and slots <@ array['early','morning','lunch','after','night','weekend']),
  goal smallint not null default 3 check (goal between 2 and 5),
  mode text not null default 'either' check (mode in ('pair','crew','either')),
  line text check (char_length(line) <= 80),
  kids smallint check (kids between 0 and 9),
  paused_until date,
  pledged_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.wb_crews (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('pair','crew')),
  name text check (name is null or char_length(name) between 2 and 30),
  zone smallint not null check (zone between 0 and 7),
  goal smallint not null check (goal between 2 and 5),
  max_size smallint not null check (max_size between 2 and 5),
  note text check (char_length(note) <= 80),
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);

create table public.wb_members (
  crew_id uuid not null references public.wb_crews(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  status text not null check (status in ('active','invited','requested')),
  by_user uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  joined_at timestamptz,
  primary key (crew_id, user_id)
);
create unique index wb_members_one_active on public.wb_members(user_id) where status = 'active';
create index wb_members_user on public.wb_members(user_id);
create index wb_members_by on public.wb_members(by_user, created_at);

create table public.wb_checkins (
  user_id uuid not null references public.profiles(id) on delete cascade,
  day date not null,
  created_at timestamptz not null default now(),
  primary key (user_id, day)
);

create table public.wb_workouts (
  id uuid primary key default gen_random_uuid(),
  crew_id uuid not null references public.wb_crews(id) on delete cascade,
  created_by uuid references public.profiles(id) on delete set null,
  starts_at timestamptz not null,
  type smallint not null check (type between 0 and 9),
  place text not null check (char_length(place) between 2 and 60),
  note text check (char_length(note) <= 140),
  created_at timestamptz not null default now()
);
create index wb_workouts_crew on public.wb_workouts(crew_id, starts_at);
create index wb_workouts_start on public.wb_workouts(starts_at);
create index wb_workouts_by on public.wb_workouts(created_by, created_at);

create table public.wb_hi5s (
  from_user uuid not null references public.profiles(id) on delete cascade,
  to_user uuid not null references public.profiles(id) on delete cascade,
  day date not null,
  created_at timestamptz not null default now(),
  primary key (from_user, to_user, day)
);
create index wb_hi5s_to on public.wb_hi5s(to_user, day);

create table public.wb_nudges (
  id bigint generated always as identity primary key,
  from_user uuid not null references public.profiles(id) on delete cascade,
  to_user uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
create index wb_nudges_to on public.wb_nudges(to_user, created_at);
create index wb_nudges_from on public.wb_nudges(from_user, created_at);

create table public.wb_blocks (
  blocker uuid not null references public.profiles(id) on delete cascade,
  blocked uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker, blocked)
);
create index wb_blocks_blocked on public.wb_blocks(blocked);

create table public.wb_bans (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table public.wb_reports (
  id bigint generated always as identity primary key,
  reporter uuid references public.profiles(id) on delete set null,
  reported uuid references public.profiles(id) on delete set null,
  reason smallint not null check (reason between 0 and 4),
  note text check (char_length(note) <= 300),
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);
create index wb_reports_reporter on public.wb_reports(reporter, created_at);
create index wb_reports_reported on public.wb_reports(reported);

create table public.wb_push_subs (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  endpoint text not null unique check (char_length(endpoint) <= 1000),
  p256dh text not null,
  auth text not null,
  fails smallint not null default 0,
  last_ok_at timestamptz,
  created_at timestamptz not null default now()
);
create index wb_push_subs_user on public.wb_push_subs(user_id);

create table public.wb_prefs (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  plans boolean not null default true,
  social boolean not null default true,
  streak boolean not null default true,
  updated_at timestamptz not null default now()
);

create table public.wb_outbox (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  title text not null,
  body text not null,
  url text not null default '/buddies/',
  send_after timestamptz not null default now(),
  taken_at timestamptz,
  sent_at timestamptz,
  tries smallint not null default 0,
  created_at timestamptz not null default now()
);
create index wb_outbox_todo on public.wb_outbox(send_after) where sent_at is null;
create index wb_outbox_user on public.wb_outbox(user_id, created_at);

create table public.wb_sent (
  key text primary key,
  created_at timestamptz not null default now()
);

alter table public.wb_profiles enable row level security;
alter table public.wb_crews enable row level security;
alter table public.wb_members enable row level security;
alter table public.wb_checkins enable row level security;
alter table public.wb_workouts enable row level security;
alter table public.wb_hi5s enable row level security;
alter table public.wb_nudges enable row level security;
alter table public.wb_blocks enable row level security;
alter table public.wb_bans enable row level security;
alter table public.wb_reports enable row level security;
alter table public.wb_push_subs enable row level security;
alter table public.wb_prefs enable row level security;
alter table public.wb_outbox enable row level security;
alter table public.wb_sent enable row level security;

revoke all on public.wb_profiles, public.wb_crews, public.wb_members, public.wb_checkins, public.wb_workouts,
  public.wb_hi5s, public.wb_nudges, public.wb_blocks, public.wb_bans, public.wb_reports, public.wb_push_subs,
  public.wb_prefs, public.wb_outbox, public.wb_sent from anon, authenticated;

-- ---------- small helpers (internal) ----------
create function public.wb_today() returns date language sql stable set search_path = public as
$$ select (now() at time zone 'America/New_York')::date $$;

create function public.wb_uid() returns uuid language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'members only' using errcode = '42501'; end if;
  return auth.uid();
end $$;

create function public.wb_me() returns public.wb_profiles language plpgsql stable security definer set search_path = public as $$
declare me public.wb_profiles;
begin
  select * into me from public.wb_profiles where user_id = public.wb_uid();
  if not found then raise exception 'join buddies first' using errcode = '42501'; end if;
  return me;
end $$;

create function public.wb_name(p_user uuid) returns text language sql stable security definer set search_path = public as
$$ select first_name || case when last_initial <> '' then ' ' || last_initial || '.' else '' end from public.wb_profiles where user_id = p_user $$;

create function public.wb_type_name(i int) returns text language sql immutable set search_path = public as
$$ select coalesce((array['Lifting','Running','Cycling','HIIT / CrossFit','Climbing','BJJ / martial arts','Swimming','Walking / hiking','Pickleball / tennis','Mobility / yoga'])[i + 1], 'Workout') $$;

create function public.wb_crew_of(p_user uuid) returns uuid language sql stable security definer set search_path = public as
$$ select crew_id from public.wb_members where user_id = p_user and status = 'active' $$;

create function public.wb_crew_size(p_crew uuid) returns int language sql stable security definer set search_path = public as
$$ select count(*)::int from public.wb_members where crew_id = p_crew and status = 'active' $$;

create function public.wb_blocked(a uuid, b uuid) returns boolean language sql stable security definer set search_path = public as
$$ select exists (select 1 from public.wb_blocks where (blocker = a and blocked = b) or (blocker = b and blocked = a)) $$;

-- mirrors NEAR in the page: viewer a, other b
create function public.wb_near(a smallint, b smallint) returns boolean language sql immutable set search_path = public as
$$ select a = 7 or b = 7 or (a::int, b::int) in ((0,2),(0,6),(1,5),(2,0),(2,3),(3,2),(4,5),(5,1),(5,4),(5,2),(6,0)) $$;

-- mirrors score() in the page
create function public.wb_score(az smallint, aty smallint[], asl text[], ag smallint, bz smallint, bt smallint[], bsl text[], bg smallint)
returns int language sql immutable set search_path = public as $$
  select least(98,
      case when az = bz then 35 when public.wb_near(az, bz) then 20 else 0 end
    + least(35, 22 * cardinality(array(select unnest(asl) intersect select unnest(bsl))))
    + least(22, 14 * cardinality(array(select unnest(aty) intersect select unnest(bt))))
    + case when abs(ag - bg) <= 1 then 8 else 0 end)
$$;

create function public.wb_has_address(t text) returns boolean language sql immutable set search_path = public as $$
  select coalesce(t, '') ~* '\m\d{1,6}\s+([[:alnum:].]+\s+){0,4}(st|street|ave|avenue|rd|road|dr|drive|ln|lane|ct|court|blvd|boulevard|way|cir|circle|pl|ter|terrace|trl|pkwy|parkway|hwy|highway)\M'
      or coalesce(t, '') ~* '\m(my|your|his|our)\s+(house|place|garage|home|apartment|apt|condo|backyard)\M'
      or coalesce(t, '') ~* '\m(apt|unit|suite|ste)\.?\s*#?\s*\d'
$$;

-- weeks start Monday, America/New_York. A crew week counts when the crew's check-ins
-- that week reach goal x active members. This week counts as soon as it's hit.
create function public.wb_crew_streak(p_crew uuid) returns int language plpgsql stable security definer set search_path = public as $$
declare ws date := date_trunc('week', public.wb_today())::date; c public.wb_crews; n int; need int; w date; k int; s int := 0; st date;
begin
  select * into c from public.wb_crews where id = p_crew;
  if not found then return 0; end if;
  n := public.wb_crew_size(p_crew);
  if n < 2 then return 0; end if;
  need := c.goal * n;
  st := date_trunc('week', (c.created_at at time zone 'America/New_York'))::date;
  select count(*) into k from public.wb_checkins ch join public.wb_members m on m.user_id = ch.user_id and m.crew_id = p_crew and m.status = 'active'
    where ch.day >= ws and ch.day < ws + 7;
  if k >= need then s := 1; end if;
  w := ws - 7;
  while w >= st and s < 520 loop
    select count(*) into k from public.wb_checkins ch join public.wb_members m on m.user_id = ch.user_id and m.crew_id = p_crew and m.status = 'active'
      where ch.day >= w and ch.day < w + 7;
    exit when k < need;
    s := s + 1; w := w - 7;
  end loop;
  return s;
end $$;

create function public.wb_user_streak(p_user uuid) returns int language plpgsql stable security definer set search_path = public as $$
declare ws date := date_trunc('week', public.wb_today())::date; p public.wb_profiles; w date; k int; s int := 0; st date;
begin
  select * into p from public.wb_profiles where user_id = p_user;
  if not found then return 0; end if;
  st := date_trunc('week', (p.created_at at time zone 'America/New_York'))::date;
  select count(*) into k from public.wb_checkins where user_id = p_user and day >= ws and day < ws + 7;
  if k >= p.goal then s := 1; end if;
  w := ws - 7;
  while w >= st and s < 520 loop
    select count(*) into k from public.wb_checkins where user_id = p_user and day >= w and day < w + 7;
    exit when k < p.goal;
    s := s + 1; w := w - 7;
  end loop;
  return s;
end $$;

-- queue a phone notification, if the member has one set up and wants this kind.
-- Social pings that land 10 PM to 5 AM wait until 5:30 AM.
create function public.wb_notify(p_user uuid, p_cat text, p_title text, p_body text, p_url text default '/buddies/#crew')
returns void language plpgsql security definer set search_path = public as $$
declare pr public.wb_prefs; h int := extract(hour from (now() at time zone 'America/New_York')); sa timestamptz := now();
begin
  if p_user is null or not exists (select 1 from public.wb_push_subs where user_id = p_user) then return; end if;
  if exists (select 1 from public.wb_profiles where user_id = p_user and paused_until >= public.wb_today()) then return; end if;
  select * into pr from public.wb_prefs where user_id = p_user;
  if found and ((p_cat = 'plans' and not pr.plans) or (p_cat = 'social' and not pr.social) or (p_cat = 'streak' and not pr.streak)) then return; end if;
  if (select count(*) from public.wb_outbox where user_id = p_user and created_at > now() - interval '1 day') >= 25 then return; end if;
  if p_cat <> 'plans' and (h >= 22 or h < 5) then
    sa := ((public.wb_today() + case when h >= 22 then 1 else 0 end) + time '05:30') at time zone 'America/New_York';
  end if;
  insert into public.wb_outbox (user_id, title, body, url, send_after) values (p_user, left(p_title, 60), left(p_body, 180), coalesce(p_url, '/buddies/'), sa);
end $$;

create function public.wb_drop_from_crew(p_user uuid) returns void language plpgsql security definer set search_path = public as $$
declare cid uuid := public.wb_crew_of(p_user);
begin
  if cid is null then return; end if;
  delete from public.wb_members where crew_id = cid and user_id = p_user;
  delete from public.wb_members where crew_id = cid and status = 'invited' and by_user = p_user;
  if public.wb_crew_size(cid) = 0 then delete from public.wb_crews where id = cid; end if;
end $$;

create function public.wb_activate(p_crew uuid, p_user uuid, p_actor uuid) returns void language plpgsql security definer set search_path = public as $$
declare c public.wb_crews; n int; old uuid; nm text := public.wb_name(p_user); r record;
begin
  select * into c from public.wb_crews where id = p_crew for update;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  n := public.wb_crew_size(p_crew);
  if n >= c.max_size then raise exception 'crew full'; end if;
  if exists (select 1 from public.wb_members m where m.crew_id = p_crew and m.status = 'active' and public.wb_blocked(m.user_id, p_user)) then
    raise exception 'not available'; end if;
  old := public.wb_crew_of(p_user);
  if old is not null then
    if public.wb_crew_size(old) >= 2 then raise exception 'already in a crew'; end if;
    delete from public.wb_crews where id = old;   -- he was waiting alone; drop the empty crew and its pending invites
  end if;
  update public.wb_members set status = 'active', joined_at = now() where crew_id = p_crew and user_id = p_user;
  if n + 1 >= c.max_size then delete from public.wb_members where crew_id = p_crew and status <> 'active'; end if;
  for r in select user_id from public.wb_members where crew_id = p_crew and status = 'active' and user_id <> p_user loop
    perform public.wb_notify(r.user_id, 'social', coalesce(nm, 'A dad') || ' is in',
      case when c.kind = 'pair' then 'You have a workout buddy. Plan the first one.' else 'New dad in ' || coalesce(c.name, 'your crew') || '. Plan the next workout.' end);
  end loop;
  if p_actor <> p_user then
    perform public.wb_notify(p_user, 'social', 'You''re in', coalesce(c.name, public.wb_name(p_actor), 'Your buddy') || ' said yes. Plan the first workout.');
  end if;
end $$;

-- ---------- the one read the page needs ----------
create function public.wb_state() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  uid uuid := public.wb_uid();
  td date := public.wb_today();
  ws date := date_trunc('week', public.wb_today())::date;
  me public.wb_profiles;
  cid uuid;
  c public.wb_crews;
  res jsonb;
begin
  res := jsonb_build_object('today', td, 'week_start', ws, 'admin', public.is_admin(),
    'display_name', (select display_name from public.profiles where id = uid),
    'banned', exists (select 1 from public.wb_bans where user_id = uid),
    'prefs', coalesce((select jsonb_build_object('plans', plans, 'social', social, 'streak', streak) from public.wb_prefs where user_id = uid),
                      '{"plans":true,"social":true,"streak":true}'::jsonb),
    'push', (select count(*) from public.wb_push_subs where user_id = uid),
    'vapid', (select decrypted_secret from vault.decrypted_secrets where name = 'wb_vapid_public'));
  select * into me from public.wb_profiles where user_id = uid;
  if not found then return res || jsonb_build_object('profile', null); end if;

  res := res || jsonb_build_object(
    'profile', jsonb_build_object('name', public.wb_name(uid), 'zone', me.zone, 'types', me.types, 'slots', me.slots, 'goal', me.goal,
       'mode', me.mode, 'line', me.line, 'kids', me.kids, 'paused_until', me.paused_until),
    'my_week', (select coalesce(jsonb_agg(day order by day), '[]') from public.wb_checkins where user_id = uid and day >= ws),
    'my_streak', public.wb_user_streak(uid),
    'my_total', (select count(*) from public.wb_checkins where user_id = uid));

  cid := public.wb_crew_of(uid);
  if cid is not null then
    select * into c from public.wb_crews where id = cid;
    res := res || jsonb_build_object('crew', jsonb_build_object(
      'id', c.id, 'kind', c.kind, 'name', c.name, 'zone', c.zone, 'goal', c.goal, 'max', c.max_size, 'note', c.note, 'since', c.created_at,
      'streak', public.wb_crew_streak(c.id),
      'members', (select jsonb_agg(jsonb_build_object('id', m.user_id, 'me', m.user_id = uid, 'name', public.wb_name(m.user_id), 'goal', p.goal,
            'zone', p.zone, 'types', p.types, 'kids', p.kids,
            'week', (select coalesce(jsonb_agg(k.day order by k.day), '[]') from public.wb_checkins k where k.user_id = m.user_id and k.day >= ws))
            order by m.joined_at)
          from public.wb_members m join public.wb_profiles p on p.user_id = m.user_id where m.crew_id = c.id and m.status = 'active'),
      'pending', (select coalesce(jsonb_agg(jsonb_build_object('id', m.user_id, 'status', m.status, 'name', public.wb_name(m.user_id), 'zone', p.zone,
            'types', p.types, 'slots', p.slots, 'goal', p.goal, 'line', p.line, 'kids', p.kids, 'at', m.created_at) order by m.created_at), '[]')
          from public.wb_members m join public.wb_profiles p on p.user_id = m.user_id where m.crew_id = c.id and m.status <> 'active'),
      'plans', (select coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'at', w.starts_at, 'type', w.type, 'place', w.place, 'note', w.note,
            'by', public.wb_name(w.created_by), 'mine', w.created_by = uid) order by w.starts_at), '[]')
          from (select * from public.wb_workouts where crew_id = c.id and starts_at > now() - interval '3 hours' order by starts_at limit 6) w),
      'feed', (select coalesce(jsonb_agg(jsonb_build_object('user', k.user_id, 'name', public.wb_name(k.user_id), 'day', k.day, 'at', k.created_at,
            'hi5', (select count(*) from public.wb_hi5s h where h.to_user = k.user_id and h.day = k.day),
            'mine', exists (select 1 from public.wb_hi5s h where h.to_user = k.user_id and h.day = k.day and h.from_user = uid))
            order by k.created_at desc), '[]')
          from (select k.* from public.wb_checkins k join public.wb_members m on m.user_id = k.user_id and m.crew_id = c.id and m.status = 'active'
                where k.day >= td - 13 order by k.created_at desc limit 20) k)
    ));
  end if;

  res := res || jsonb_build_object(
    'invites', (select coalesce(jsonb_agg(jsonb_build_object('crew', cr.id, 'kind', cr.kind, 'name', cr.name, 'zone', cr.zone, 'goal', cr.goal,
          'by', public.wb_name(m.by_user), 'by_id', m.by_user, 'at', m.created_at,
          'members', (select jsonb_agg(public.wb_name(a.user_id)) from public.wb_members a where a.crew_id = cr.id and a.status = 'active'))
          order by m.created_at desc), '[]')
        from public.wb_members m join public.wb_crews cr on cr.id = m.crew_id where m.user_id = uid and m.status = 'invited'),
    'asked', (select coalesce(jsonb_agg(jsonb_build_object('crew', cr.id, 'name', cr.name)), '[]')
        from public.wb_members m join public.wb_crews cr on cr.id = m.crew_id where m.user_id = uid and m.status = 'requested'),
    'nudges', (select coalesce(jsonb_agg(jsonb_build_object('name', public.wb_name(n.from_user), 'at', n.created_at) order by n.created_at desc), '[]')
        from public.wb_nudges n where n.to_user = uid and n.created_at > now() - interval '2 days'),
    'matches', (select coalesce(jsonb_agg(x.j order by x.s desc), '[]') from (
        select public.wb_score(me.zone, me.types, me.slots, me.goal, p.zone, p.types, p.slots, p.goal) s,
          jsonb_build_object('id', p.user_id, 'name', public.wb_name(p.user_id), 'zone', p.zone, 'types', p.types, 'slots', p.slots, 'goal', p.goal,
            'mode', p.mode, 'line', p.line, 'kids', p.kids,
            'invited', exists (select 1 from public.wb_members i where i.user_id = p.user_id and i.crew_id = cid and i.status = 'invited')) j
        from public.wb_profiles p
        where p.user_id <> uid and (p.paused_until is null or p.paused_until < td)
          and not exists (select 1 from public.wb_bans b where b.user_id = p.user_id)
          and not public.wb_blocked(uid, p.user_id)
          and not exists (select 1 from public.wb_members a where a.user_id = p.user_id and a.status = 'active'
                          and (a.crew_id = cid or public.wb_crew_size(a.crew_id) >= 2))
        order by 1 desc limit 40) x),
    'crews', (select coalesce(jsonb_agg(x.j order by x.s desc), '[]') from (
        select public.wb_score(me.zone, me.types, me.slots, me.goal, cr.zone, g.types, g.slots, cr.goal) s,
          jsonb_build_object('id', cr.id, 'name', cr.name, 'zone', cr.zone, 'goal', cr.goal, 'max', cr.max_size, 'note', cr.note,
            'types', g.types, 'slots', g.slots, 'members', g.names, 'count', g.n,
            'asked', exists (select 1 from public.wb_members r where r.crew_id = cr.id and r.user_id = uid and r.status = 'requested'),
            'invited', exists (select 1 from public.wb_members r where r.crew_id = cr.id and r.user_id = uid and r.status = 'invited')) j
        from public.wb_crews cr
        cross join lateral (select
            public.wb_crew_size(cr.id) n,
            (select jsonb_agg(public.wb_name(m.user_id) order by m.joined_at) from public.wb_members m where m.crew_id = cr.id and m.status = 'active') names,
            array(select distinct t from public.wb_members m join public.wb_profiles p on p.user_id = m.user_id cross join unnest(p.types) t
                  where m.crew_id = cr.id and m.status = 'active')::smallint[] types,
            array(select distinct t from public.wb_members m join public.wb_profiles p on p.user_id = m.user_id cross join unnest(p.slots) t
                  where m.crew_id = cr.id and m.status = 'active')::text[] slots) g
        where cr.kind = 'crew' and cr.id is distinct from cid and g.n between 1 and cr.max_size - 1
          and not exists (select 1 from public.wb_members m where m.crew_id = cr.id and m.status = 'active' and public.wb_blocked(uid, m.user_id))
        order by 1 desc limit 20) x));
  return res;
end $$;

-- ---------- actions (each returns fresh wb_state) ----------
create function public.wb_save_profile(p jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.wb_uid(); dn text; fn text; li text; t smallint[]; s text[]; z int; g int; md text; ln text; kd int;
begin
  if exists (select 1 from public.wb_bans where user_id = uid) then raise exception 'not available'; end if;
  if coalesce((p ->> 'pledge')::boolean, false) is not true then raise exception 'pledge required' using errcode = '22023'; end if;
  select display_name into dn from public.profiles where id = uid;
  dn := btrim(regexp_replace(coalesce(dn, ''), '[^[:alpha:] .''-]', '', 'g'));
  fn := left(split_part(dn, ' ', 1), 20);
  if fn = '' then fn := 'Dad'; end if;
  li := upper(left(regexp_replace(split_part(dn, ' ', 2), '[^[:alpha:]]', '', 'g'), 1));
  t := array(select distinct x::smallint from jsonb_array_elements_text(coalesce(p -> 'types', '[]')) x order by 1);
  s := array(select distinct x from jsonb_array_elements_text(coalesce(p -> 'slots', '[]')) x);
  z := (p ->> 'zone')::int; g := coalesce((p ->> 'goal')::int, 3); md := coalesce(p ->> 'mode', 'either');
  ln := nullif(btrim(regexp_replace(left(coalesce(p ->> 'line', ''), 80), '[[:cntrl:]]', '', 'g')), '');
  kd := nullif(p ->> 'kids', '')::int;
  if public.wb_has_address(ln) then raise exception 'public place only' using errcode = '22023'; end if;
  insert into public.wb_profiles (user_id, first_name, last_initial, zone, types, slots, goal, mode, line, kids)
  values (uid, fn, li, z, t, s, g, md, ln, kd)
  on conflict (user_id) do update set first_name = excluded.first_name, last_initial = excluded.last_initial, zone = excluded.zone,
    types = excluded.types, slots = excluded.slots, goal = excluded.goal, mode = excluded.mode, line = excluded.line, kids = excluded.kids,
    updated_at = now();
  insert into public.wb_prefs (user_id) values (uid) on conflict do nothing;
  return public.wb_state();
end $$;

create function public.wb_invite(p_user uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare me public.wb_profiles := public.wb_me(); uid uuid := me.user_id; tgt public.wb_profiles; cid uuid; c public.wb_crews; ex public.wb_members;
begin
  select * into tgt from public.wb_profiles where user_id = p_user;
  if not found or p_user = uid or tgt.paused_until >= public.wb_today() or public.wb_blocked(uid, p_user)
     or exists (select 1 from public.wb_bans where user_id = p_user)
     or coalesce(public.wb_crew_size(public.wb_crew_of(p_user)), 0) >= 2 then
    raise exception 'not available'; end if;
  if (select count(*) from public.wb_members where by_user = uid and created_at > now() - interval '1 day') >= 12 then
    raise exception 'slow down' using errcode = '54000'; end if;
  cid := public.wb_crew_of(uid);
  if cid is null then
    insert into public.wb_crews (kind, zone, goal, max_size, created_by) values ('pair', me.zone, me.goal, 2, uid) returning id into cid;
    insert into public.wb_members (crew_id, user_id, status, by_user, joined_at) values (cid, uid, 'active', uid, now());
  end if;
  select * into c from public.wb_crews where id = cid;
  if public.wb_crew_size(cid) >= c.max_size then raise exception 'crew full'; end if;
  select * into ex from public.wb_members where crew_id = cid and user_id = p_user;
  if found then
    if ex.status = 'requested' then perform public.wb_activate(cid, p_user, uid); return public.wb_state(); end if;
    raise exception 'already pending';
  end if;
  if (select count(*) from public.wb_members where crew_id = cid and status = 'invited') >= 3 then raise exception 'too many pending'; end if;
  insert into public.wb_members (crew_id, user_id, status, by_user) values (cid, p_user, 'invited', uid);
  perform public.wb_notify(p_user, 'social', public.wb_name(uid) || ' wants to train with you',
    case when c.kind = 'pair' then 'Buddy request. Open Workout Buddies to say yes.'
         else 'Invite to ' || coalesce(c.name, 'a crew') || '. Open Workout Buddies to say yes.' end);
  return public.wb_state();
end $$;

create function public.wb_create_crew(p_name text, p_note text, p_max int) returns jsonb language plpgsql security definer set search_path = public as $$
declare me public.wb_profiles := public.wb_me(); uid uuid := me.user_id; nm text; nt text; cid uuid;
begin
  nm := btrim(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]]', '', 'g'));
  nt := nullif(btrim(regexp_replace(left(coalesce(p_note, ''), 80), '[[:cntrl:]]', '', 'g')), '');
  if char_length(nm) not between 2 and 30 then raise exception 'name required' using errcode = '22023'; end if;
  if coalesce(p_max, 0) not between 3 and 5 then raise exception 'bad size' using errcode = '22023'; end if;
  if public.wb_has_address(nm) or public.wb_has_address(nt) then raise exception 'public place only' using errcode = '22023'; end if;
  if (select count(*) from public.wb_crews where created_by = uid and created_at > now() - interval '1 day') >= 3 then
    raise exception 'slow down' using errcode = '54000'; end if;
  cid := public.wb_crew_of(uid);
  if cid is not null then
    if public.wb_crew_size(cid) >= 2 then raise exception 'already in a crew'; end if;
    delete from public.wb_crews where id = cid;
  end if;
  insert into public.wb_crews (kind, name, zone, goal, max_size, note, created_by) values ('crew', nm, me.zone, me.goal, p_max, nt, uid) returning id into cid;
  insert into public.wb_members (crew_id, user_id, status, by_user, joined_at) values (cid, uid, 'active', uid, now());
  return public.wb_state();
end $$;

create function public.wb_ask_join(p_crew uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare me public.wb_profiles := public.wb_me(); uid uuid := me.user_id; c public.wb_crews; n int; mine uuid; ex public.wb_members; r record;
begin
  select * into c from public.wb_crews where id = p_crew;
  if not found or c.kind <> 'crew' then raise exception 'not found' using errcode = 'P0002'; end if;
  n := public.wb_crew_size(p_crew);
  if n = 0 then raise exception 'not found' using errcode = 'P0002'; end if;
  if n >= c.max_size then raise exception 'crew full'; end if;
  if exists (select 1 from public.wb_members m where m.crew_id = p_crew and m.status = 'active' and public.wb_blocked(uid, m.user_id)) then
    raise exception 'not available'; end if;
  mine := public.wb_crew_of(uid);
  if mine = p_crew then return public.wb_state(); end if;
  if mine is not null and public.wb_crew_size(mine) >= 2 then raise exception 'already in a crew'; end if;
  select * into ex from public.wb_members where crew_id = p_crew and user_id = uid;
  if found then
    if ex.status = 'invited' then perform public.wb_activate(p_crew, uid, uid); return public.wb_state(); end if;
    raise exception 'already pending';
  end if;
  if (select count(*) from public.wb_members where by_user = uid and created_at > now() - interval '1 day') >= 12 then
    raise exception 'slow down' using errcode = '54000'; end if;
  if (select count(*) from public.wb_members where user_id = uid and status = 'requested') >= 3 then raise exception 'too many pending'; end if;
  insert into public.wb_members (crew_id, user_id, status, by_user) values (p_crew, uid, 'requested', uid);
  for r in select user_id from public.wb_members where crew_id = p_crew and status = 'active' loop
    perform public.wb_notify(r.user_id, 'social', public.wb_name(uid) || ' wants in', 'Asked to join ' || coalesce(c.name, 'your crew') || '. Open Workout Buddies to say yes.');
  end loop;
  return public.wb_state();
end $$;

-- accept/decline an invite (the invited dad), accept/decline a request (any crew member),
-- withdraw your own request, or cancel an invite your crew sent.
create function public.wb_respond(p_crew uuid, p_user uuid, p_accept boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.wb_uid(); r public.wb_members; am boolean;
begin
  select * into r from public.wb_members where crew_id = p_crew and user_id = p_user for update;
  if not found or r.status = 'active' then raise exception 'not found' using errcode = 'P0002'; end if;
  am := exists (select 1 from public.wb_members where crew_id = p_crew and user_id = uid and status = 'active');
  if r.status = 'invited' then
    if uid = p_user then
      if p_accept then perform public.wb_activate(p_crew, p_user, uid);
      else delete from public.wb_members where crew_id = p_crew and user_id = p_user; end if;
    elsif am and not p_accept then delete from public.wb_members where crew_id = p_crew and user_id = p_user;
    else raise exception 'not allowed' using errcode = '42501'; end if;
  else
    if uid = p_user and not p_accept then delete from public.wb_members where crew_id = p_crew and user_id = p_user;
    elsif am then
      if p_accept then perform public.wb_activate(p_crew, p_user, uid);
      else delete from public.wb_members where crew_id = p_crew and user_id = p_user; end if;
    else raise exception 'not allowed' using errcode = '42501'; end if;
  end if;
  return public.wb_state();
end $$;

create function public.wb_leave() returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.wb_drop_from_crew(public.wb_uid());
  return public.wb_state();
end $$;

create function public.wb_checkin() returns jsonb language plpgsql security definer set search_path = public as $$
declare me public.wb_profiles := public.wb_me(); uid uuid := me.user_id; td date := public.wb_today(); r record;
begin
  insert into public.wb_checkins (user_id, day) values (uid, td) on conflict do nothing;
  if found then
    for r in select m.user_id from public.wb_members m
             where m.crew_id = public.wb_crew_of(uid) and m.status = 'active' and m.user_id <> uid
               and not exists (select 1 from public.wb_checkins k where k.user_id = m.user_id and k.day = td) loop
      perform public.wb_notify(r.user_id, 'social', public.wb_name(uid) || ' checked in', 'Your move. Tap I went when you''re done.');
    end loop;
  end if;
  return public.wb_state();
end $$;

create function public.wb_undo_checkin() returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.wb_uid(); td date := public.wb_today();
begin
  delete from public.wb_checkins where user_id = uid and day = td;
  delete from public.wb_hi5s where to_user = uid and day = td;
  return public.wb_state();
end $$;

create function public.wb_plan(p_at timestamptz, p_type int, p_place text, p_note text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me public.wb_profiles := public.wb_me(); uid uuid := me.user_id; cid uuid := public.wb_crew_of(me.user_id); pl text; nt text; r record;
begin
  if cid is null then raise exception 'no crew'; end if;
  if p_at is null or p_at < now() - interval '10 minutes' or p_at > now() + interval '60 days' then raise exception 'date out of range' using errcode = '22023'; end if;
  if p_type is null or p_type not between 0 and 9 then raise exception 'bad type' using errcode = '22023'; end if;
  pl := btrim(regexp_replace(coalesce(p_place, ''), '[[:cntrl:]]', '', 'g'));
  nt := nullif(btrim(regexp_replace(left(coalesce(p_note, ''), 140), '[[:cntrl:]]', '', 'g')), '');
  if char_length(pl) not between 2 and 60 then raise exception 'place required' using errcode = '22023'; end if;
  if public.wb_has_address(pl) or public.wb_has_address(nt) then raise exception 'public place only' using errcode = '22023'; end if;
  if (select count(*) from public.wb_workouts where created_by = uid and created_at > now() - interval '1 day') >= 10 then
    raise exception 'slow down' using errcode = '54000'; end if;
  if (select count(*) from public.wb_workouts where crew_id = cid and starts_at > now()) >= 12 then raise exception 'too many plans'; end if;
  insert into public.wb_workouts (crew_id, created_by, starts_at, type, place, note) values (cid, uid, p_at, p_type, pl, nt);
  for r in select user_id from public.wb_members where crew_id = cid and status = 'active' and user_id <> uid loop
    perform public.wb_notify(r.user_id, 'plans', public.wb_name(uid) || ' planned ' || public.wb_type_name(p_type),
      to_char(p_at at time zone 'America/New_York', 'Dy Mon FMDD, FMHH12:MI AM') || ' at ' || pl || '. Add it to your calendar in the app.');
  end loop;
  return public.wb_state();
end $$;

create function public.wb_cancel_plan(p_id uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.wb_uid(); w public.wb_workouts; r record;
begin
  delete from public.wb_workouts where id = p_id and created_by = uid and crew_id = public.wb_crew_of(uid) returning * into w;
  if found and w.starts_at > now() then
    for r in select user_id from public.wb_members where crew_id = w.crew_id and status = 'active' and user_id <> uid loop
      perform public.wb_notify(r.user_id, 'plans', 'Plan called off', public.wb_name(uid) || ' cancelled ' || public.wb_type_name(w.type) || ' on '
        || to_char(w.starts_at at time zone 'America/New_York', 'Dy Mon FMDD') || '. Pick a new time?');
    end loop;
  end if;
  return public.wb_state();
end $$;

create function public.wb_hi5(p_user uuid, p_day date) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.wb_uid(); cid uuid := public.wb_crew_of(auth.uid()); td date := public.wb_today();
begin
  if p_user = uid or cid is null or not exists (select 1 from public.wb_members where crew_id = cid and user_id = p_user and status = 'active') then
    raise exception 'not available'; end if;
  if p_day is null or p_day < td - 7 or p_day > td or not exists (select 1 from public.wb_checkins where user_id = p_user and day = p_day) then
    raise exception 'not found' using errcode = 'P0002'; end if;
  insert into public.wb_hi5s (from_user, to_user, day) values (uid, p_user, p_day) on conflict do nothing;
  if found then
    perform public.wb_notify(p_user, 'social', public.wb_name(uid) || ' high-fived you', 'For your ' || to_char(p_day, 'FMDay') || ' workout. Keep it rolling.');
  end if;
  return public.wb_state();
end $$;

create function public.wb_nudge(p_user uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.wb_uid(); cid uuid := public.wb_crew_of(auth.uid()); k int; g int; ws date := date_trunc('week', public.wb_today())::date;
begin
  if p_user = uid or cid is null or not exists (select 1 from public.wb_members where crew_id = cid and user_id = p_user and status = 'active') then
    raise exception 'not available'; end if;
  if exists (select 1 from public.wb_nudges where from_user = uid and to_user = p_user and created_at > now() - interval '20 hours') then
    raise exception 'already nudged' using errcode = '54000'; end if;
  if (select count(*) from public.wb_nudges where from_user = uid and created_at > now() - interval '1 day') >= 6 then
    raise exception 'slow down' using errcode = '54000'; end if;
  insert into public.wb_nudges (from_user, to_user) values (uid, p_user);
  select count(*) into k from public.wb_checkins where user_id = p_user and day >= ws;
  select goal into g from public.wb_profiles where user_id = p_user;
  perform public.wb_notify(p_user, 'social', public.wb_name(uid) || ' is coming to get you',
    case when k >= g then 'You already hit your goal this week. Go again?' else 'You''re at ' || k || ' of ' || g || ' this week. Let''s go.' end);
  return public.wb_state();
end $$;

create function public.wb_block(p_user uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.wb_uid(); cid uuid;
begin
  if p_user is null or p_user = uid then raise exception 'not available'; end if;
  insert into public.wb_blocks (blocker, blocked) values (uid, p_user) on conflict do nothing;
  cid := public.wb_crew_of(uid);
  if cid is not null and exists (select 1 from public.wb_members where crew_id = cid and user_id = p_user and status = 'active') then
    perform public.wb_drop_from_crew(uid);   -- blocking takes you out of a crew you share with him
  end if;
  delete from public.wb_members where user_id = p_user and status <> 'active' and crew_id = public.wb_crew_of(uid);
  delete from public.wb_members where user_id = uid and status <> 'active' and crew_id = public.wb_crew_of(p_user);
  return public.wb_state();
end $$;

create function public.wb_report(p_user uuid, p_reason int, p_note text, p_block boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.wb_uid(); r record;
begin
  if p_user is null or p_user = uid or not exists (select 1 from public.wb_profiles where user_id = p_user) then raise exception 'not found' using errcode = 'P0002'; end if;
  if p_reason is null or p_reason not between 0 and 4 then raise exception 'bad reason' using errcode = '22023'; end if;
  if (select count(*) from public.wb_reports where reporter = uid and created_at > now() - interval '1 day') >= 5 then
    raise exception 'slow down' using errcode = '54000'; end if;
  insert into public.wb_reports (reporter, reported, reason, note)
  values (uid, p_user, p_reason, nullif(btrim(regexp_replace(left(coalesce(p_note, ''), 300), '[[:cntrl:]]', ' ', 'g')), ''));
  for r in select id from public.profiles where is_admin loop
    perform public.wb_notify(r.id, 'social', 'New Workout Buddies report', 'Open Workout Buddies to review it.', '/buddies/#admin');
  end loop;
  if coalesce(p_block, false) then return public.wb_block(p_user); end if;
  return public.wb_state();
end $$;

create function public.wb_save_push(p_endpoint text, p_p256dh text, p_auth text) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.wb_uid(); fresh boolean;
begin
  if coalesce(p_endpoint, '') !~ '^https://(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|[a-z0-9-]+\.notify\.windows\.com|web\.push\.apple\.com)/'
     or char_length(p_endpoint) > 1000
     or coalesce(p_p256dh, '') !~ '^[A-Za-z0-9_-]{80,100}={0,2}$'
     or coalesce(p_auth, '') !~ '^[A-Za-z0-9_-]{16,32}={0,2}$' then
    raise exception 'bad subscription' using errcode = '22023'; end if;
  fresh := not exists (select 1 from public.wb_push_subs where user_id = uid);
  insert into public.wb_push_subs (user_id, endpoint, p256dh, auth) values (uid, p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth, fails = 0, created_at = now();
  delete from public.wb_push_subs where user_id = uid and id not in (select id from public.wb_push_subs where user_id = uid order by created_at desc limit 5);
  insert into public.wb_prefs (user_id) values (uid) on conflict do nothing;
  if fresh then
    perform public.wb_notify(uid, 'plans', 'Reminders are on', 'You''ll get a heads up the night before and 1 hour before each workout.', '/buddies/#crew');
  end if;
  return public.wb_state();
end $$;

create function public.wb_drop_push(p_endpoint text) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  delete from public.wb_push_subs where user_id = public.wb_uid() and endpoint = p_endpoint;
  return public.wb_state();
end $$;

create function public.wb_save_prefs(p_plans boolean, p_social boolean, p_streak boolean) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  insert into public.wb_prefs (user_id, plans, social, streak) values (public.wb_uid(), coalesce(p_plans, true), coalesce(p_social, true), coalesce(p_streak, true))
  on conflict (user_id) do update set plans = excluded.plans, social = excluded.social, streak = excluded.streak, updated_at = now();
  return public.wb_state();
end $$;

create function public.wb_pause(p_days int) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if p_days is null or p_days not between 0 and 90 then raise exception 'bad length' using errcode = '22023'; end if;
  update public.wb_profiles set paused_until = case when p_days = 0 then null else public.wb_today() + p_days end, updated_at = now()
  where user_id = public.wb_uid();
  return public.wb_state();
end $$;

create function public.wb_wipe(p_user uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.wb_drop_from_crew(p_user);
  delete from public.wb_members where user_id = p_user;
  delete from public.wb_members where by_user = p_user and status = 'invited';
  delete from public.wb_checkins where user_id = p_user;
  delete from public.wb_hi5s where from_user = p_user or to_user = p_user;
  delete from public.wb_nudges where from_user = p_user or to_user = p_user;
  delete from public.wb_push_subs where user_id = p_user;
  delete from public.wb_prefs where user_id = p_user;
  delete from public.wb_outbox where user_id = p_user;
  delete from public.wb_blocks where blocker = p_user;
  update public.wb_crews set created_by = null where created_by = p_user;
  update public.wb_workouts set created_by = null where created_by = p_user;
  delete from public.wb_profiles where user_id = p_user;
end $$;

create function public.wb_delete_me() returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.wb_wipe(public.wb_uid());
  return public.wb_state();
end $$;

create function public.wb_admin_reports() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.wb_uid();
  if not public.is_admin() then raise exception 'admins only' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'at', r.created_at, 'reason', r.reason, 'note', r.note, 'resolved', r.resolved_at,
      'reporter', (select display_name from public.profiles where id = r.reporter),
      'reported', (select display_name from public.profiles where id = r.reported), 'reported_id', r.reported,
      'banned', exists (select 1 from public.wb_bans b where b.user_id = r.reported)) order by r.resolved_at nulls first, r.created_at desc), '[]')
    from (select * from public.wb_reports order by created_at desc limit 100) r);
end $$;

create function public.wb_admin_resolve(p_id bigint, p_ban boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare who uuid;
begin
  perform public.wb_uid();
  if not public.is_admin() then raise exception 'admins only' using errcode = '42501'; end if;
  update public.wb_reports set resolved_at = now() where id = p_id returning reported into who;
  if coalesce(p_ban, false) and who is not null then
    insert into public.wb_bans (user_id) values (who) on conflict do nothing;
    perform public.wb_wipe(who);
  end if;
  return public.wb_admin_reports();
end $$;

-- ---------- push worker hooks (service role only) ----------
create function public.wb_take_outbox(p_limit int) returns jsonb language plpgsql security definer set search_path = public as $$
declare res jsonb;
begin
  with t as (
    select id from public.wb_outbox
    where sent_at is null and send_after <= now() and tries < 3 and (taken_at is null or taken_at < now() - interval '2 minutes')
    order by id limit least(greatest(coalesce(p_limit, 50), 1), 100) for update skip locked),
  u as (update public.wb_outbox o set taken_at = now(), tries = o.tries + 1 from t where o.id = t.id returning o.*)
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'title', u.title, 'body', u.body, 'url', u.url,
      'subs', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]')
               from public.wb_push_subs s where s.user_id = u.user_id))), '[]')
  into res from u;
  return res;
end $$;

create function public.wb_push_done(p jsonb) returns void language plpgsql security definer set search_path = public as $$
begin
  update public.wb_outbox set sent_at = now() where id in (select x::bigint from jsonb_array_elements_text(coalesce(p -> 'sent', '[]')) x);
  delete from public.wb_push_subs where id in (select x::bigint from jsonb_array_elements_text(coalesce(p -> 'gone', '[]')) x);
  update public.wb_push_subs set last_ok_at = now(), fails = 0 where id in (select x::bigint from jsonb_array_elements_text(coalesce(p -> 'ok', '[]')) x);
  update public.wb_push_subs set fails = fails + 1 where id in (select x::bigint from jsonb_array_elements_text(coalesce(p -> 'failed', '[]')) x);
  delete from public.wb_push_subs where fails >= 10;
end $$;

-- ---------- reminders, run every minute by pg_cron ----------
create function public.wb_tick() returns void language plpgsql security definer set search_path = public as $$
declare
  nyt timestamp := now() at time zone 'America/New_York';
  h int := extract(hour from nyt); dow int := extract(dow from nyt);
  td date := public.wb_today(); ws date := date_trunc('week', public.wb_today())::date;
  r record; sec text;
begin
  -- 1 hour before
  for r in select w.id, w.type, w.place, w.starts_at, m.user_id from public.wb_workouts w
           join public.wb_members m on m.crew_id = w.crew_id and m.status = 'active'
           where w.starts_at between now() + interval '45 minutes' and now() + interval '65 minutes' loop
    insert into public.wb_sent (key) values ('h1:' || r.id || ':' || r.user_id) on conflict do nothing;
    if found then
      perform public.wb_notify(r.user_id, 'plans', public.wb_type_name(r.type) || ' in 1 hour',
        to_char(r.starts_at at time zone 'America/New_York', 'FMHH12:MI AM') || ' at ' || r.place || '. Your crew is counting on you.');
    end if;
  end loop;
  -- night before, 8 PM
  if h = 20 then
    for r in select w.id, w.type, w.place, w.starts_at, m.user_id from public.wb_workouts w
             join public.wb_members m on m.crew_id = w.crew_id and m.status = 'active'
             where (w.starts_at at time zone 'America/New_York')::date = td + 1 loop
      insert into public.wb_sent (key) values ('nb:' || r.id || ':' || r.user_id) on conflict do nothing;
      if found then
        perform public.wb_notify(r.user_id, 'plans', 'Tomorrow: ' || public.wb_type_name(r.type),
          to_char(r.starts_at at time zone 'America/New_York', 'FMHH12:MI AM') || ' at ' || r.place || '. Lay your stuff out tonight.');
      end if;
    end loop;
  end if;
  -- streak saver, Saturday 9 AM
  if dow = 6 and h = 9 then
    for r in select p.user_id, p.goal, (select count(*) from public.wb_checkins k where k.user_id = p.user_id and k.day >= ws)::int k
             from public.wb_profiles p where public.wb_crew_of(p.user_id) is not null loop
      if r.k < r.goal and r.goal - r.k <= 2 then
        insert into public.wb_sent (key) values ('ss:' || ws || ':' || r.user_id) on conflict do nothing;
        if found then
          perform public.wb_notify(r.user_id, 'streak', 'Streak saver', 'You''re at ' || r.k || ' of ' || r.goal || ' this week. Get '
            || (r.goal - r.k) || ' more in by Sunday to keep it alive.');
        end if;
      end if;
    end loop;
  end if;
  -- plan the week, Sunday 6 PM, for crews with nothing on the calendar
  if dow = 0 and h = 18 then
    for r in select m.user_id from public.wb_members m join public.wb_crews c on c.id = m.crew_id
             where m.status = 'active' and public.wb_crew_size(c.id) >= 2
               and not exists (select 1 from public.wb_workouts w where w.crew_id = c.id and w.starts_at between now() and now() + interval '7 days') loop
      insert into public.wb_sent (key) values ('wk:' || ws || ':' || r.user_id) on conflict do nothing;
      if found then
        perform public.wb_notify(r.user_id, 'plans', 'Plan your week', 'Nothing on the calendar yet. Pick a day and time in one tap.');
      end if;
    end loop;
  end if;
  -- housekeeping
  delete from public.wb_sent where created_at < now() - interval '40 days';
  delete from public.wb_outbox where (sent_at is not null or tries >= 3) and created_at < now() - interval '7 days';
  delete from public.wb_crews c where c.created_at < now() - interval '10 minutes'
    and not exists (select 1 from public.wb_members m where m.crew_id = c.id and m.status = 'active');
  delete from public.wb_workouts where starts_at < now() - interval '90 days';
  delete from public.wb_nudges where created_at < now() - interval '60 days';
  -- wake the push worker only when something is waiting
  if exists (select 1 from public.wb_outbox where sent_at is null and send_after <= now() and tries < 3
             and (taken_at is null or taken_at < now() - interval '2 minutes')) then
    select decrypted_secret into sec from vault.decrypted_secrets where name = 'wb_push_secret';
    if sec is not null then
      perform net.http_post(url := 'https://kurlodkqnhvldqtnrjmw.supabase.co/functions/v1/wb-push',
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-wb-secret', sec), body := '{}'::jsonb, timeout_milliseconds := 20000);
    end if;
  end if;
end $$;

-- ---------- who may call what ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'wb\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', f.sig);
  end loop;
end $$;

grant execute on function public.wb_state(), public.wb_save_profile(jsonb), public.wb_invite(uuid), public.wb_create_crew(text, text, int),
  public.wb_ask_join(uuid), public.wb_respond(uuid, uuid, boolean), public.wb_leave(), public.wb_checkin(), public.wb_undo_checkin(),
  public.wb_plan(timestamptz, int, text, text), public.wb_cancel_plan(uuid), public.wb_hi5(uuid, date), public.wb_nudge(uuid),
  public.wb_block(uuid), public.wb_report(uuid, int, text, boolean), public.wb_save_push(text, text, text), public.wb_drop_push(text),
  public.wb_save_prefs(boolean, boolean, boolean), public.wb_pause(int), public.wb_delete_me(), public.wb_admin_reports(),
  public.wb_admin_resolve(bigint, boolean) to authenticated;
grant execute on function public.wb_take_outbox(int), public.wb_push_done(jsonb) to service_role;

select cron.schedule('wb-tick', '* * * * *', 'select public.wb_tick()');

-- Push setup. Secrets live only in Supabase Vault and never leave the database except to the wb-push function.
-- The shared tick secret is made here; the VAPID key pair is made by the wb-push function on its first run.
select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'wb_push_secret', 'Workout Buddies: tick to wb-push shared secret')
where not exists (select 1 from vault.secrets where name = 'wb_push_secret');

create or replace function public.wb_push_config() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'secret', (select decrypted_secret from vault.decrypted_secrets where name = 'wb_push_secret'),
    'pub', (select decrypted_secret from vault.decrypted_secrets where name = 'wb_vapid_public'),
    'priv', (select decrypted_secret from vault.decrypted_secrets where name = 'wb_vapid_private'))
$$;

create or replace function public.wb_set_vapid(p_pub text, p_priv text) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from vault.secrets where name in ('wb_vapid_public', 'wb_vapid_private')) then return false; end if;
  if coalesce(p_pub, '') !~ '^[A-Za-z0-9_-]{86,88}$' or coalesce(p_priv, '') !~ '^[A-Za-z0-9_-]{42,44}$' then
    raise exception 'bad key' using errcode = '22023'; end if;
  perform vault.create_secret(p_pub, 'wb_vapid_public', 'Workout Buddies: web push VAPID public key');
  perform vault.create_secret(p_priv, 'wb_vapid_private', 'Workout Buddies: web push VAPID private key');
  return true;
end $$;

revoke all on function public.wb_push_config(), public.wb_set_vapid(text, text) from public, anon, authenticated;
grant execute on function public.wb_push_config(), public.wb_set_vapid(text, text) to service_role;
