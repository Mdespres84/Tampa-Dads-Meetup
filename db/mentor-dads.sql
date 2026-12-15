-- Mentor Dads (Level 2 vetting). Applied to the live database Dec 14, 2026 (migration mentor_dads).
-- Privacy model, same as Workout Buddies: every md_ table has RLS on, no policies and no grants
-- to anon/authenticated. The page talks only to md_* security-definer functions, which check
-- auth.uid(). Admin answers (phone, references, background yes/no, notes) are only ever
-- returned to admins. Mentor and mentee see each other's name and email only once matched.
--
-- Level 2 vetting checklist an admin ticks before Approve is allowed:
--   tenure   : active member 30+ days (site account or the Facebook group)
--   meetups  : a team member has met him at 2+ meetups
--   ref1/ref2: both references contacted and vouched (one outside family)
--   call     : 20-minute video chat done
--   registry : public sex offender registry (NSOPW) searched, no match (date kept)
-- Days since he joined the site and meetups he RSVP'd to on the site are shown beside the
-- checklist as evidence. They are not enforced by themselves, because the site is new and most
-- members come from the Facebook group, so an admin confirms tenure by hand.

-- ---------- tables ----------
create table public.md_applications (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  status text not null default 'review' check (status in ('review','approved','declined','withdrawn')),
  phone text not null check (char_length(phone) between 7 and 25),
  zone smallint not null check (zone between 0 and 8),
  answers jsonb not null,
  roads smallint[] not null check (cardinality(roads) between 1 and 12 and roads <@ array[0,1,2,3,4,5,6,7,8,9,10,11]::smallint[]),
  refs jsonb not null,
  disclose boolean not null,
  hours text not null check (hours in ('2','4','more')),
  max_load smallint not null default 1 check (max_load between 1 and 3),
  agreed_at timestamptz not null default now(),
  checklist jsonb not null default '{}'::jsonb,
  admin_note text check (char_length(admin_note) <= 1000),
  submitted_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid
);

create table public.md_mentors (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  stage text not null default 'starter' check (stage in ('starter','full','paused','removed')),
  roads smallint[] not null,
  zone smallint not null,
  max_load smallint not null default 1,
  approved_at timestamptz not null default now(),
  full_at timestamptz,
  renew_by date not null default ((now() at time zone 'America/New_York')::date + 365),
  pause_note text check (char_length(pause_note) <= 300)
);

create table public.md_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  topics smallint[] not null check (cardinality(topics) between 1 and 3 and topics <@ array[0,1,2,3,4,5,6,7,8,9,10,11,12]::smallint[]),
  zone smallint not null check (zone between 0 and 8),
  meet text not null check (meet in ('coffee','walk','group','video')),
  note text check (char_length(note) <= 600),
  status text not null default 'open' check (status in ('open','matched','closed')),
  created_at timestamptz not null default now()
);
create unique index md_one_open_request on public.md_requests(user_id) where status = 'open';

create table public.md_matches (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references public.md_requests(id) on delete cascade,
  mentor_id uuid not null references public.profiles(id) on delete cascade,
  mentee_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'active' check (status in ('active','ended')),
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  ended_by uuid,
  check (mentor_id <> mentee_id)
);
create unique index md_one_active_match_per_mentee on public.md_matches(mentee_id) where status = 'active';

create table public.md_checkins (
  id bigint generated always as identity primary key,
  match_id uuid not null references public.md_matches(id) on delete cascade,
  day smallint not null check (day in (30,90)),
  due_at timestamptz not null,
  helping smallint check (helping between 0 and 2),
  uneasy boolean,
  note text check (char_length(note) <= 500),
  answered_at timestamptz,
  seen_by_admin boolean not null default false,
  unique (match_id, day)
);

create table public.md_reports (
  id bigint generated always as identity primary key,
  match_id uuid references public.md_matches(id) on delete set null,
  reporter uuid not null references public.profiles(id) on delete cascade,
  about uuid not null references public.profiles(id) on delete cascade,
  reason text not null check (char_length(reason) between 3 and 800),
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  action text check (action in ('dismiss','resume','remove'))
);

alter table public.md_applications enable row level security;
alter table public.md_mentors enable row level security;
alter table public.md_requests enable row level security;
alter table public.md_matches enable row level security;
alter table public.md_checkins enable row level security;
alter table public.md_reports enable row level security;
revoke all on public.md_applications, public.md_mentors, public.md_requests, public.md_matches,
  public.md_checkins, public.md_reports from anon, authenticated;

-- ---------- helpers (internal) ----------
create function public.md_uid() returns uuid language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'members only' using errcode = '42501'; end if;
  return auth.uid();
end $$;

create function public.md_admin() returns uuid language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'admins only' using errcode = '42501'; end if;
  return auth.uid();
end $$;

create function public.md_today() returns date language sql stable set search_path = public as
$$ select (now() at time zone 'America/New_York')::date $$;

create function public.md_name(p uuid) returns text language sql stable security definer set search_path = public as
$$ select coalesce(display_name, 'Member') from public.profiles where id = p $$;

create function public.md_email(p uuid) returns text language sql stable security definer set search_path = public, auth as
$$ select email::text from auth.users where id = p $$;

create function public.md_member_days(p uuid) returns int language sql stable security definer set search_path = public as
$$ select greatest(0, (public.md_today() - (created_at at time zone 'America/New_York')::date))::int from public.profiles where id = p $$;

create function public.md_meetups(p uuid) returns int language sql stable security definer set search_path = public as
$$ select count(*)::int from public.rsvps r join public.events e on e.id = r.event_id
   where r.user_id = p and e.date < public.md_today() $$;

create function public.md_load(p uuid) returns int language sql stable security definer set search_path = public as
$$ select count(*)::int from public.md_matches where mentor_id = p and status = 'active' $$;

create function public.md_txt(j jsonb, k text, lo int, hi int) returns text language plpgsql immutable set search_path = public as $$
declare v text := btrim(coalesce(j ->> k, ''));
begin
  if char_length(v) < lo then raise exception 'answer required: %', k using errcode = '22023'; end if;
  if char_length(v) > hi then raise exception 'answer too long: %', k using errcode = '22023'; end if;
  return v;
end $$;

create function public.md_pub_match(m public.md_matches, viewer uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', m.id, 'status', m.status, 'started_at', m.started_at, 'ended_at', m.ended_at,
    'role', case when viewer = m.mentor_id then 'mentor' else 'mentee' end,
    'name', public.md_name(case when viewer = m.mentor_id then m.mentee_id else m.mentor_id end),
    'email', case when m.status = 'active' then public.md_email(case when viewer = m.mentor_id then m.mentee_id else m.mentor_id end) end,
    'starter', (select stage = 'starter' from public.md_mentors where user_id = m.mentor_id),
    'topics', (select topics from public.md_requests where id = m.request_id),
    'meet', (select meet from public.md_requests where id = m.request_id),
    'note', case when viewer = m.mentor_id then (select note from public.md_requests where id = m.request_id) end,
    'checkin', case when viewer = m.mentee_id and m.status = 'active' then (
      select jsonb_build_object('id', c.id, 'day', c.day) from public.md_checkins c
      where c.match_id = m.id and c.answered_at is null and c.due_at <= now() order by c.day limit 1) end)
$$;

-- ---------- member functions ----------
create function public.md_state() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare uid uuid := public.md_uid(); a public.md_applications; mt public.md_mentors; res jsonb;
begin
  select * into a from public.md_applications where user_id = uid;
  select * into mt from public.md_mentors where user_id = uid;
  res := jsonb_build_object(
    'me', jsonb_build_object('name', public.md_name(uid), 'days', public.md_member_days(uid),
                             'meetups', public.md_meetups(uid), 'admin', public.is_admin()),
    'application', case when a.user_id is null then null else
      jsonb_build_object('status', a.status, 'submitted_at', a.submitted_at, 'decided_at', a.decided_at) end,
    'mentor', case when mt.user_id is null or mt.stage = 'removed' then null else
      jsonb_build_object('stage', mt.stage, 'approved_at', mt.approved_at, 'full_at', mt.full_at,
                         'renew_by', mt.renew_by, 'load', public.md_load(uid), 'max_load', mt.max_load) end,
    'request', (select jsonb_build_object('id', id, 'status', status, 'topics', topics, 'zone', zone, 'meet', meet, 'created_at', created_at)
                from public.md_requests where user_id = uid and status = 'open'),
    'matches', coalesce((select jsonb_agg(public.md_pub_match(m, uid) order by m.started_at desc)
                from public.md_matches m where (m.mentor_id = uid or m.mentee_id = uid)
                and (m.status = 'active' or m.ended_at > now() - interval '30 days')), '[]'::jsonb));
  return res;
end $$;

create function public.md_apply(p jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid(); prev text; ans jsonb; r jsonb; roads smallint[];
begin
  select status into prev from public.md_applications where user_id = uid;
  if prev in ('review','approved') or exists (select 1 from public.md_mentors where user_id = uid and stage = 'removed' and coalesce(pause_note, '') not like 'stepped down%') then raise exception 'already applied' using errcode = '23505'; end if;
  if prev = 'declined' and exists (select 1 from public.md_applications where user_id = uid and decided_at > now() - interval '90 days') then
    raise exception 'apply again later' using errcode = '42501'; end if;
  if coalesce((p ->> 'registry')::boolean, false) is not true or coalesce((p ->> 'code')::boolean, false) is not true
     or coalesce((p ->> 'remove')::boolean, false) is not true or coalesce((p ->> 'commit')::boolean, false) is not true
     or coalesce((p ->> 'refok')::boolean, false) is not true then
    raise exception 'consent required' using errcode = '22023'; end if;
  if (p ->> 'disclose') not in ('yes','no') then raise exception 'answer required: disclose' using errcode = '22023'; end if;
  ans := jsonb_build_object(
    'tenure', public.md_txt(p, 'tenure', 1, 40), 'meetups', public.md_txt(p, 'meetups', 2, 200),
    'kids', public.md_txt(p, 'kids', 1, 10), 'years', public.md_txt(p, 'years', 1, 20),
    'story', public.md_txt(p, 'story', 20, 1200), 'why', public.md_txt(p, 'why', 20, 1000),
    'wish', public.md_txt(p, 'wish', 10, 1000),
    's1', public.md_txt(p, 's1', 10, 800), 's2', public.md_txt(p, 's2', 10, 800),
    's3', public.md_txt(p, 's3', 10, 800), 's4', public.md_txt(p, 's4', 10, 800));
  r := jsonb_build_array(
    jsonb_build_object('name', public.md_txt(p, 'r1n', 2, 80), 'contact', public.md_txt(p, 'r1c', 5, 120)),
    jsonb_build_object('name', public.md_txt(p, 'r2n', 2, 80), 'contact', public.md_txt(p, 'r2c', 5, 120)));
  select coalesce(array_agg(distinct x::smallint), '{}') into roads from jsonb_array_elements_text(coalesce(p -> 'roads', '[]')) x;
  insert into public.md_applications as t (user_id, status, phone, zone, answers, roads, refs, disclose, hours, max_load,
                                      agreed_at, checklist, admin_note, submitted_at, decided_at, decided_by)
  values (uid, 'review', public.md_txt(p, 'phone', 7, 25), (p ->> 'zone')::smallint, ans, roads, r,
          p ->> 'disclose' = 'yes', p ->> 'hours', coalesce((p ->> 'load')::smallint, 1), now(), '{}', null, now(), null, null)
  on conflict (user_id) do update set status = 'review', phone = excluded.phone, zone = excluded.zone, answers = excluded.answers,
    roads = excluded.roads, refs = excluded.refs, disclose = excluded.disclose, hours = excluded.hours, max_load = excluded.max_load,
    agreed_at = now(), checklist = '{}', admin_note = null, submitted_at = now(), decided_at = null, decided_by = null;
  return public.md_state();
end $$;

create function public.md_withdraw() returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid();
begin
  delete from public.md_applications where user_id = uid and status = 'review';
  update public.md_applications set status = 'withdrawn', decided_at = now() where user_id = uid and status = 'approved'
    and exists (select 1 from public.md_mentors where user_id = uid and stage in ('starter','full'));
  -- A paused mentor (report waiting) can't step down quietly: the record stays for the admin.
  update public.md_mentors set stage = 'removed', pause_note = 'stepped down while paused' where user_id = uid and stage = 'paused';
  delete from public.md_mentors where user_id = uid and stage in ('starter','full');
  update public.md_matches set status = 'ended', ended_at = now(), ended_by = uid where mentor_id = uid and status = 'active';
  return public.md_state();
end $$;

create function public.md_request(p jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid(); t smallint[];
begin
  if coalesce((p ->> 'code')::boolean, false) is not true then raise exception 'consent required' using errcode = '22023'; end if;
  if exists (select 1 from public.md_matches where mentee_id = uid and status = 'active') then
    raise exception 'already matched' using errcode = '23505'; end if;
  if exists (select 1 from public.md_requests where user_id = uid and created_at > now() - interval '1 day' and status = 'closed') then
    raise exception 'slow down' using errcode = '54000'; end if;
  select coalesce(array_agg(distinct x::smallint), '{}') into t from jsonb_array_elements_text(coalesce(p -> 'topics', '[]')) x;
  insert into public.md_requests (user_id, topics, zone, meet, note)
  values (uid, t, (p ->> 'zone')::smallint, p ->> 'meet', nullif(btrim(coalesce(p ->> 'note', '')), ''));
  return public.md_state();
exception when unique_violation then raise exception 'already pending' using errcode = '23505';
end $$;

create function public.md_cancel_request() returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update public.md_requests set status = 'closed' where user_id = public.md_uid() and status = 'open';
  return public.md_state();
end $$;

create function public.md_end(p_match uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid();
begin
  update public.md_matches set status = 'ended', ended_at = now(), ended_by = uid
  where id = p_match and status = 'active' and (mentor_id = uid or mentee_id = uid);
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  update public.md_requests set status = 'closed' where id = (select request_id from public.md_matches where id = p_match);
  return public.md_state();
end $$;

create function public.md_checkin(p_id bigint, p_helping int, p_uneasy boolean, p_note text) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid();
begin
  update public.md_checkins c set helping = p_helping, uneasy = p_uneasy, note = nullif(btrim(coalesce(p_note, '')), ''), answered_at = now()
  from public.md_matches m
  where c.id = p_id and c.match_id = m.id and m.mentee_id = uid and c.answered_at is null and p_helping between 0 and 2;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  return public.md_state();
end $$;

-- A report pauses the mentor straight away until an admin looks at it.
create function public.md_report(p_match uuid, p_reason text) returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid(); m public.md_matches; other uuid;
begin
  select * into m from public.md_matches where id = p_match and (mentor_id = uid or mentee_id = uid);
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  if (select count(*) from public.md_reports where reporter = uid and created_at > now() - interval '1 day') >= 3 then
    raise exception 'slow down' using errcode = '54000'; end if;
  other := case when uid = m.mentor_id then m.mentee_id else m.mentor_id end;
  insert into public.md_reports (match_id, reporter, about, reason) values (m.id, uid, other, btrim(coalesce(p_reason, '')));
  if other = m.mentor_id then
    update public.md_mentors set stage = 'paused', pause_note = 'report waiting for review' where user_id = other and stage in ('starter','full');
  end if;
  update public.md_matches set status = 'ended', ended_at = now(), ended_by = uid where id = m.id and status = 'active';
  return public.md_state();
end $$;

create function public.md_delete_me() returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid();
begin
  -- Removes his applications, requests, matches and check-ins. Reports stay (they are safety records),
  -- and so does a paused or removed mentor record, so nobody can erase a problem by deleting.
  update public.md_mentors set stage = 'removed', pause_note = 'deleted data while paused' where user_id = uid and stage = 'paused';
  delete from public.md_mentors where user_id = uid and stage in ('starter','full');
  delete from public.md_applications where user_id = uid
    and not exists (select 1 from public.md_mentors where user_id = uid and stage = 'removed');
  delete from public.md_matches where mentor_id = uid or mentee_id = uid;
  delete from public.md_requests where user_id = uid;
  return public.md_state();
end $$;

-- ---------- admin functions ----------
create function public.md_admin_state() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare aid uuid := public.md_admin();
begin
  return jsonb_build_object(
    'applications', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', a.user_id, 'name', public.md_name(a.user_id), 'email', public.md_email(a.user_id), 'phone', a.phone,
        'status', a.status, 'zone', a.zone, 'roads', a.roads, 'answers', a.answers, 'refs', a.refs, 'disclose', a.disclose,
        'hours', a.hours, 'max_load', a.max_load, 'checklist', a.checklist, 'admin_note', a.admin_note,
        'submitted_at', a.submitted_at, 'days', public.md_member_days(a.user_id), 'site_meetups', public.md_meetups(a.user_id),
        'past', (select x.pause_note from public.md_mentors x where x.user_id = a.user_id and x.stage = 'removed'))
        order by a.submitted_at) from public.md_applications a where a.status = 'review'), '[]'::jsonb),
    'requests', coalesce((select jsonb_agg(jsonb_build_object(
        'id', r.id, 'name', public.md_name(r.user_id), 'topics', r.topics, 'zone', r.zone, 'meet', r.meet, 'note', r.note,
        'created_at', r.created_at,
        'suggest', coalesce((select jsonb_agg(s order by (s ->> 'score')::int desc) from (
            select jsonb_build_object('user_id', mt.user_id, 'name', public.md_name(mt.user_id), 'stage', mt.stage,
                     'load', public.md_load(mt.user_id), 'max_load', mt.max_load, 'zone', mt.zone,
                     'score', (select count(*) from unnest(r.topics) t where t = any(mt.roads)) * 10 + case when mt.zone = r.zone then 5 else 0 end) s
            from public.md_mentors mt
            where mt.stage in ('starter','full') and mt.user_id <> r.user_id and public.md_load(mt.user_id) < mt.max_load
            limit 20) q), '[]'::jsonb))
        order by r.created_at) from public.md_requests r where r.status = 'open'), '[]'::jsonb),
    'mentors', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', mt.user_id, 'name', public.md_name(mt.user_id), 'stage', mt.stage, 'roads', mt.roads, 'zone', mt.zone,
        'load', public.md_load(mt.user_id), 'max_load', mt.max_load, 'approved_at', mt.approved_at, 'full_at', mt.full_at,
        'renew_by', mt.renew_by, 'pause_note', mt.pause_note,
        'can_promote', mt.stage = 'starter' and mt.approved_at <= now() - interval '90 days'
          and not exists (select 1 from public.md_checkins c join public.md_matches m on m.id = c.match_id where m.mentor_id = mt.user_id and c.uneasy)
          and not exists (select 1 from public.md_reports rp where rp.about = mt.user_id and coalesce(rp.action, '') <> 'dismiss'))
        order by mt.approved_at) from public.md_mentors mt where mt.stage <> 'removed'), '[]'::jsonb),
    'matches', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'mentor', public.md_name(m.mentor_id), 'mentee', public.md_name(m.mentee_id),
        'started_at', m.started_at) order by m.started_at desc) from public.md_matches m where m.status = 'active'), '[]'::jsonb),
    'flags', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'day', c.day, 'helping', c.helping, 'uneasy', c.uneasy, 'note', c.note,
        'mentor', public.md_name(m.mentor_id), 'mentee', public.md_name(m.mentee_id), 'answered_at', c.answered_at) order by c.answered_at)
        from public.md_checkins c join public.md_matches m on m.id = c.match_id
        where c.answered_at is not null and not c.seen_by_admin and (c.uneasy or c.helping = 0 or c.note is not null)), '[]'::jsonb),
    'reports', coalesce((select jsonb_agg(jsonb_build_object('id', rp.id, 'reason', rp.reason, 'created_at', rp.created_at,
        'reporter', public.md_name(rp.reporter), 'about', public.md_name(rp.about), 'about_id', rp.about,
        'about_is_mentor', exists (select 1 from public.md_mentors x where x.user_id = rp.about)) order by rp.created_at)
        from public.md_reports rp where rp.resolved_at is null), '[]'::jsonb));
end $$;

create function public.md_admin_check(p_user uuid, p_key text, p_value boolean, p_note text) returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin();
begin
  if p_key not in ('tenure','meetups','ref1','ref2','call','registry') then raise exception 'bad checklist item' using errcode = '22023'; end if;
  update public.md_applications set
    checklist = case when p_value
      then checklist || jsonb_build_object(p_key, jsonb_build_object('by', public.md_name(aid), 'on', public.md_today()))
      else checklist - p_key end,
    admin_note = case when p_note is null then admin_note else left(btrim(p_note), 1000) end
  where user_id = p_user and status = 'review';
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  return public.md_admin_state();
end $$;

create function public.md_admin_note(p_user uuid, p_note text) returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin();
begin
  update public.md_applications set admin_note = left(nullif(btrim(coalesce(p_note, '')), ''), 1000) where user_id = p_user and status = 'review';
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  return public.md_admin_state();
end $$;

create function public.md_admin_decide(p_user uuid, p_approve boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin(); a public.md_applications;
begin
  select * into a from public.md_applications where user_id = p_user and status = 'review' for update;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  if p_approve then
    if p_user = aid then raise exception 'ask another admin' using errcode = '42501'; end if;
    if not (a.checklist ?& array['tenure','meetups','ref1','ref2','call','registry']) then
      raise exception 'checklist incomplete' using errcode = '22023'; end if;
    insert into public.md_mentors (user_id, stage, roads, zone, max_load, approved_at)
    values (p_user, 'starter', a.roads, a.zone, a.max_load, now())
    on conflict (user_id) do update set stage = 'starter', roads = excluded.roads, zone = excluded.zone,
      max_load = excluded.max_load, approved_at = now(), full_at = null, pause_note = null,
      renew_by = public.md_today() + 365;
  end if;
  update public.md_applications set status = case when p_approve then 'approved' else 'declined' end,
    decided_at = now(), decided_by = aid where user_id = p_user;
  return public.md_admin_state();
end $$;

create function public.md_admin_match(p_request uuid, p_mentor uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin(); r public.md_requests; mt public.md_mentors; mid uuid;
begin
  select * into r from public.md_requests where id = p_request and status = 'open' for update;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  select * into mt from public.md_mentors where user_id = p_mentor and stage in ('starter','full') for update;
  if not found then raise exception 'not available' using errcode = 'P0002'; end if;
  if p_mentor = r.user_id then raise exception 'not available' using errcode = '22023'; end if;
  if public.md_load(p_mentor) >= mt.max_load then raise exception 'mentor full' using errcode = '22023'; end if;
  insert into public.md_matches (request_id, mentor_id, mentee_id) values (r.id, p_mentor, r.user_id) returning id into mid;
  insert into public.md_checkins (match_id, day, due_at) values (mid, 30, now() + interval '30 days'), (mid, 90, now() + interval '90 days');
  update public.md_requests set status = 'matched' where id = r.id;
  return public.md_admin_state();
end $$;

create function public.md_admin_mentor(p_user uuid, p_action text, p_note text) returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin(); hit boolean;
begin
  if p_action = 'promote' then
    update public.md_mentors set stage = 'full', full_at = now() where user_id = p_user and stage = 'starter' and approved_at <= now() - interval '90 days';
  elsif p_action = 'pause' then
    update public.md_mentors set stage = 'paused', pause_note = left(btrim(coalesce(p_note, '')), 300) where user_id = p_user and stage in ('starter','full');
  elsif p_action = 'resume' then
    update public.md_mentors set stage = case when full_at is null then 'starter' else 'full' end, pause_note = null where user_id = p_user and stage = 'paused';
  elsif p_action = 'renew' then
    update public.md_mentors set renew_by = public.md_today() + 365 where user_id = p_user and stage <> 'removed';
  elsif p_action = 'remove' then
    update public.md_mentors set stage = 'removed', pause_note = coalesce(nullif(left(btrim(coalesce(p_note, '')), 300), ''), 'removed by an admin') where user_id = p_user;
    hit := found;
    update public.md_matches set status = 'ended', ended_at = now(), ended_by = aid where mentor_id = p_user and status = 'active';
  else raise exception 'bad action' using errcode = '22023'; end if;
  if not coalesce(hit, found) then raise exception 'not found' using errcode = 'P0002'; end if;
  return public.md_admin_state();
end $$;

create function public.md_admin_seen(p_checkin bigint) returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin();
begin
  update public.md_checkins set seen_by_admin = true where id = p_checkin;
  return public.md_admin_state();
end $$;

create function public.md_admin_resolve(p_report bigint, p_action text) returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin(); about uuid;
begin
  if p_action not in ('dismiss','resume','remove') then raise exception 'bad action' using errcode = '22023'; end if;
  update public.md_reports set resolved_at = now(), action = p_action where id = p_report and resolved_at is null returning md_reports.about into about;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  if p_action in ('dismiss','resume') then
    update public.md_mentors set stage = case when full_at is null then 'starter' else 'full' end, pause_note = null
    where user_id = about and stage = 'paused'
      and not exists (select 1 from public.md_reports where md_reports.about = md_mentors.user_id and resolved_at is null);
  elsif p_action = 'remove' then
    update public.md_mentors set stage = 'removed', pause_note = 'removed after a report' where user_id = about;
    update public.md_matches set status = 'ended', ended_at = now(), ended_by = aid where mentor_id = about and status = 'active';
  end if;
  return public.md_admin_state();
end $$;

-- Daily tidy: declined or withdrawn applications are deleted 90 days after the decision,
-- as the page promises. Answered check-ins and ended matches go after a year.
create function public.md_tidy() returns void language sql security definer set search_path = public as $$
  delete from public.md_applications where status in ('declined','withdrawn') and decided_at < now() - interval '90 days';
  delete from public.md_matches where status = 'ended' and ended_at < now() - interval '365 days';
  delete from public.md_requests where status = 'closed' and created_at < now() - interval '365 days';
$$;

-- ---------- grants ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'md\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;

grant execute on function public.md_state(), public.md_apply(jsonb), public.md_withdraw(), public.md_request(jsonb),
  public.md_cancel_request(), public.md_end(uuid), public.md_checkin(bigint, int, boolean, text), public.md_report(uuid, text),
  public.md_delete_me(), public.md_admin_state(), public.md_admin_check(uuid, text, boolean, text), public.md_admin_note(uuid, text),
  public.md_admin_decide(uuid, boolean), public.md_admin_match(uuid, uuid), public.md_admin_mentor(uuid, text, text),
  public.md_admin_seen(bigint), public.md_admin_resolve(bigint, text) to authenticated;

select cron.schedule('md-tidy', '17 4 * * *', 'select public.md_tidy()');
