-- Mentor Dads: the rest of the gaps between the SOP and the live site (gaps 3, 4, 6, 7, 8, 15).
-- Applied Dec 15, 2026 (migration mentor_dads_gaps). Same privacy model: RLS on, no grants,
-- everything through admin-checked security-definer functions.
--   gap 3  : starters are only suggested for group-meetup requests
--   gap 4  : md_tidy pauses a mentor once his renewal date passes; Renewed lifts that pause
--   gap 6  : each reference can carry "how they know you"
--   gap 7  : admins can close a request; an open report about a dad (or a report that removed him)
--            stops new requests; removing a mentee ends his match
--   gap 8  : md_blocklist keeps a name-and-email note when a mentor is removed, with no link to his
--            account, so it survives account deletion and blocks a new application
--   gap 15 : up to 50 suggestions per request, best fit first

alter table public.md_notes drop constraint if exists md_notes_kind_check;
alter table public.md_notes add constraint md_notes_kind_check
  check (kind in ('pause','resume','remove','promote','renew','end_match','report','close_request'));

create table if not exists public.md_blocklist (
  id bigint generated always as identity primary key,
  user_id uuid,                -- no foreign key on purpose: the row outlives the account
  email text,
  name text,
  note text check (char_length(note) <= 300),
  created_at timestamptz not null default now()
);
create index if not exists md_blocklist_email on public.md_blocklist(lower(email));
create index if not exists md_blocklist_user on public.md_blocklist(user_id);
alter table public.md_blocklist enable row level security;
revoke all on public.md_blocklist from anon, authenticated;

create or replace function public.md_blocklist_add()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.stage = 'removed' and coalesce(new.pause_note, '') not like 'stepped down%'
     and (tg_op = 'INSERT' or old.stage is distinct from 'removed')
     and not exists (select 1 from public.md_blocklist where user_id = new.user_id) then
    insert into public.md_blocklist (user_id, email, name, note)
    values (new.user_id, public.md_email(new.user_id), public.md_name(new.user_id), left(new.pause_note, 300));
  end if;
  return new;
end $$;
revoke all on function public.md_blocklist_add() from public, anon, authenticated;
drop trigger if exists md_mentors_blocklist on public.md_mentors;
create trigger md_mentors_blocklist after insert or update of stage on public.md_mentors
  for each row execute function public.md_blocklist_add();

-- anyone already removed (none today) goes on the list too
insert into public.md_blocklist (user_id, email, name, note)
select m.user_id, public.md_email(m.user_id), public.md_name(m.user_id), left(m.pause_note, 300)
from public.md_mentors m
where m.stage = 'removed' and coalesce(m.pause_note, '') not like 'stepped down%'
  and not exists (select 1 from public.md_blocklist b where b.user_id = m.user_id);

create or replace function public.md_apply(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid(); prev text; ans jsonb; r jsonb; roads smallint[]; em text := lower(public.md_email(uid));
begin
  select status into prev from public.md_applications where user_id = uid;
  if prev in ('review','approved')
     or exists (select 1 from public.md_mentors where user_id = uid and stage = 'removed' and coalesce(pause_note, '') not like 'stepped down%')
     or exists (select 1 from public.md_blocklist where user_id = uid or (em is not null and lower(email) = em)) then
    raise exception 'already applied' using errcode = '23505'; end if;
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
    jsonb_strip_nulls(jsonb_build_object('name', public.md_txt(p, 'r1n', 2, 80), 'contact', public.md_txt(p, 'r1c', 5, 120),
                                         'how', nullif(left(btrim(coalesce(p ->> 'r1h', '')), 80), ''))),
    jsonb_strip_nulls(jsonb_build_object('name', public.md_txt(p, 'r2n', 2, 80), 'contact', public.md_txt(p, 'r2c', 5, 120),
                                         'how', nullif(left(btrim(coalesce(p ->> 'r2h', '')), 80), ''))));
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

create or replace function public.md_request(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid(); t smallint[];
begin
  if coalesce((p ->> 'code')::boolean, false) is not true then raise exception 'consent required' using errcode = '22023'; end if;
  if exists (select 1 from public.md_reports where about = uid and (resolved_at is null or action = 'remove')) then
    raise exception 'request paused' using errcode = '42501'; end if;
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

create or replace function public.md_admin_close_request(p_request uuid, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin(); who uuid;
begin
  update public.md_requests set status = 'closed' where id = p_request and status = 'open' returning user_id into who;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  perform public.md_log(who, 'close_request', coalesce(nullif(btrim(coalesce(p_note, '')), ''), 'Request closed'), aid);
  return public.md_admin_state();
end $$;

create or replace function public.md_tidy()
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from public.md_applications where status in ('declined','withdrawn') and decided_at < now() - interval '90 days';
  delete from public.md_matches where status = 'ended' and ended_at < now() - interval '365 days';
  delete from public.md_requests where status = 'closed' and created_at < now() - interval '365 days';
  -- gap 4: once the renewal date passes he's paused (matches carry on) until an admin presses Renewed
  with p as (update public.md_mentors set stage = 'paused', paused_by_hand = true, pause_note = 'Renewal due'
             where stage in ('starter','full') and renew_by < public.md_today() returning user_id)
  insert into public.md_notes (about, kind, body, by_user)
  select user_id, 'pause', 'Renewal date passed (automatic)', null from p;
end $$;
revoke all on function public.md_tidy() from public, anon, authenticated;

create or replace function public.md_admin_mentor(p_user uuid, p_action text, p_note text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin(); hit boolean; note text := nullif(left(btrim(coalesce(p_note, '')), 300), ''); n int;
begin
  if p_action = 'promote' then
    update public.md_mentors set stage = 'full', full_at = now()
    where user_id = p_user and stage = 'starter' and approved_at <= now() - interval '90 days';
    hit := found; if hit then perform public.md_log(p_user, 'promote', note, aid); end if;
  elsif p_action = 'promote_anyway' then
    if note is null or char_length(note) < 3 then raise exception 'note needed' using errcode = '22023'; end if;
    update public.md_mentors set stage = 'full', full_at = now()
    where user_id = p_user and stage = 'starter' and approved_at <= now() - interval '90 days';
    hit := found; if hit then perform public.md_log(p_user, 'promote', 'Promoted despite an earlier concern: ' || note, aid); end if;
  elsif p_action in ('pause', 'pause_end') then
    update public.md_mentors set stage = 'paused', paused_by_hand = true, pause_note = coalesce(note, 'paused by an admin')
    where user_id = p_user and stage in ('starter','full');
    hit := found;
    if not hit then  -- already paused by a report: mark it as a hand pause too, and keep the note
      update public.md_mentors set paused_by_hand = true, pause_note = coalesce(note, pause_note)
      where user_id = p_user and stage = 'paused';
      hit := found;
    end if;
    if hit then
      n := case when p_action = 'pause_end' then public.md_end_all(p_user, aid) else 0 end;
      perform public.md_log(p_user, 'pause', concat_ws(' · ', note, case when n > 0 then 'ended ' || n || ' match' || case when n > 1 then 'es' else '' end end), aid);
    end if;
  elsif p_action = 'end_all' then
    perform 1 from public.md_mentors where user_id = p_user and stage <> 'removed';
    hit := found;
    if hit then n := public.md_end_all(p_user, aid);
      perform public.md_log(p_user, 'end_match', concat_ws(' · ', 'ended ' || n || ' match' || case when n = 1 then '' else 'es' end, note), aid); end if;
  elsif p_action = 'resume' then
    if exists (select 1 from public.md_reports where about = p_user and resolved_at is null) then
      raise exception 'report open' using errcode = '22023'; end if;
    update public.md_mentors set stage = case when full_at is null then 'starter' else 'full' end, pause_note = null, paused_by_hand = false
    where user_id = p_user and stage = 'paused';
    hit := found; if hit then perform public.md_log(p_user, 'resume', note, aid); end if;
  elsif p_action = 'renew' then
    update public.md_mentors set renew_by = public.md_today() + 365 where user_id = p_user and stage <> 'removed';
    hit := found;
    if hit then
      perform public.md_log(p_user, 'renew', note, aid);
      -- gap 4: a pause that only happened because the renewal date passed lifts when he renews
      update public.md_mentors set stage = case when full_at is null then 'starter' else 'full' end, pause_note = null, paused_by_hand = false
      where user_id = p_user and stage = 'paused' and pause_note like 'Renewal due%'
        and not exists (select 1 from public.md_reports where about = p_user and resolved_at is null);
      if found then perform public.md_log(p_user, 'resume', 'Renewed, so the renewal pause was lifted', aid); end if;
    end if;
  elsif p_action = 'remove' then
    update public.md_mentors set stage = 'removed', paused_by_hand = false, pause_note = coalesce(note, 'removed by an admin') where user_id = p_user;
    hit := found;
    if hit then perform public.md_end_all(p_user, aid); perform public.md_log(p_user, 'remove', note, aid); end if;
  else raise exception 'bad action' using errcode = '22023'; end if;
  if not coalesce(hit, false) then raise exception 'not found' using errcode = 'P0002'; end if;
  return public.md_admin_state();
end $$;

create or replace function public.md_admin_resolve(p_report bigint, p_action text, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin(); about uuid; note text := nullif(left(btrim(coalesce(p_note, '')), 500), '');
begin
  if p_action not in ('dismiss','resume','remove') then raise exception 'bad action' using errcode = '22023'; end if;
  update public.md_reports set resolved_at = now(), action = p_action, decision_note = note
  where id = p_report and resolved_at is null returning md_reports.about into about;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  if p_action in ('dismiss','resume') then
    -- a pause an admin made by hand stays until it's lifted in the Mentors tab
    update public.md_mentors set stage = case when full_at is null then 'starter' else 'full' end, pause_note = null
    where user_id = about and stage = 'paused' and not paused_by_hand
      and not exists (select 1 from public.md_reports where md_reports.about = md_mentors.user_id and resolved_at is null);
  elsif p_action = 'remove' then
    update public.md_mentors set stage = 'removed', paused_by_hand = false, pause_note = coalesce(left(note, 300), 'removed after a report') where user_id = about;
    perform public.md_end_all(about, aid);
    -- gap 7: a mentee who's removed loses his match and any open request, and md_request turns him away
    with e as (update public.md_matches set status = 'ended', ended_at = now(), ended_by = aid
               where mentee_id = about and status = 'active' returning request_id)
    update public.md_requests set status = 'closed' where id in (select request_id from e);
    update public.md_requests set status = 'closed' where user_id = about and status = 'open';
  end if;
  perform public.md_log(about, 'report', concat_ws(' · ', 'Report #' || p_report || ': ' || p_action, note), aid);
  return public.md_admin_state();
end $$;

create or replace function public.md_admin_state()
returns jsonb language plpgsql stable security definer set search_path = public as $$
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
        'id', r.id, 'name', public.md_name(r.user_id), 'email', public.md_email(r.user_id), 'topics', r.topics, 'zone', r.zone,
        'meet', r.meet, 'note', r.note, 'created_at', r.created_at,
        'open_reports', (select count(*) from public.md_reports rp where rp.about = r.user_id and rp.resolved_at is null),
        'suggest', coalesce((select jsonb_agg(s order by (s ->> 'score')::int desc) from (
            select jsonb_build_object('user_id', mt.user_id, 'name', public.md_name(mt.user_id), 'stage', mt.stage,
                     'load', public.md_load(mt.user_id), 'max_load', mt.max_load, 'zone', mt.zone,
                     'overdue', mt.renew_by < public.md_today(), 'score', sc.score) s
            from public.md_mentors mt
            cross join lateral (select (select count(*) from unnest(r.topics) t where t = any(mt.roads)) * 10
                                       + case when mt.zone = r.zone then 5 else 0 end as score) sc
            where mt.stage in ('starter','full') and mt.user_id <> r.user_id and public.md_load(mt.user_id) < mt.max_load
              and (mt.stage = 'full' or r.meet = 'group')   -- gap 3: starters only meet at group meetups
            order by sc.score desc, mt.approved_at
            limit 50) q), '[]'::jsonb))
        order by r.created_at) from public.md_requests r where r.status = 'open'), '[]'::jsonb),
    'mentors', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', mt.user_id, 'name', public.md_name(mt.user_id), 'email', public.md_email(mt.user_id), 'stage', mt.stage,
        'roads', mt.roads, 'zone', mt.zone, 'load', public.md_load(mt.user_id), 'max_load', mt.max_load,
        'approved_at', mt.approved_at, 'full_at', mt.full_at, 'renew_by', mt.renew_by, 'pause_note', mt.pause_note,
        'paused_by_hand', mt.paused_by_hand,
        'open_reports', (select count(*) from public.md_reports rp where rp.about = mt.user_id and rp.resolved_at is null),
        'can_promote', mt.stage = 'starter' and mt.approved_at <= now() - interval '90 days'
          and not exists (select 1 from public.md_checkins c join public.md_matches m on m.id = c.match_id where m.mentor_id = mt.user_id and c.uneasy)
          and not exists (select 1 from public.md_reports rp where rp.about = mt.user_id and coalesce(rp.action, '') <> 'dismiss'),
        'notes', coalesce((select jsonb_agg(jsonb_build_object('kind', n.kind, 'body', n.body, 'by', coalesce(public.md_name(n.by_user), 'an admin'), 'at', n.created_at) order by n.created_at desc)
            from (select * from public.md_notes where about = mt.user_id order by created_at desc limit 12) n), '[]'::jsonb))
        order by mt.approved_at) from public.md_mentors mt where mt.stage <> 'removed'), '[]'::jsonb),
    'matches', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'mentor', public.md_name(m.mentor_id), 'mentor_id', m.mentor_id,
        'mentor_email', public.md_email(m.mentor_id), 'mentee', public.md_name(m.mentee_id), 'mentee_email', public.md_email(m.mentee_id),
        'started_at', m.started_at,
        'checkins', coalesce((select jsonb_agg(jsonb_build_object('day', c.day, 'due_at', c.due_at, 'answered_at', c.answered_at) order by c.day)
            from public.md_checkins c where c.match_id = m.id), '[]'::jsonb))
        order by m.started_at desc) from public.md_matches m where m.status = 'active'), '[]'::jsonb),
    'flags', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'day', c.day, 'helping', c.helping, 'uneasy', c.uneasy, 'note', c.note,
        'mentor', public.md_name(m.mentor_id), 'mentee', public.md_name(m.mentee_id), 'mentee_email', public.md_email(m.mentee_id),
        'answered_at', c.answered_at) order by c.answered_at)
        from public.md_checkins c join public.md_matches m on m.id = c.match_id
        where c.answered_at is not null and not c.seen_by_admin and (c.uneasy or c.helping = 0 or c.note is not null)), '[]'::jsonb),
    'reports', coalesce((select jsonb_agg(jsonb_build_object('id', rp.id, 'reason', rp.reason, 'created_at', rp.created_at,
        'reporter', public.md_name(rp.reporter), 'reporter_email', public.md_email(rp.reporter),
        'about', public.md_name(rp.about), 'about_id', rp.about, 'about_email', public.md_email(rp.about),
        'about_is_mentor', exists (select 1 from public.md_mentors x where x.user_id = rp.about),
        'about_paused_by_hand', coalesce((select x.paused_by_hand from public.md_mentors x where x.user_id = rp.about), false),
        'about_pause_note', (select x.pause_note from public.md_mentors x where x.user_id = rp.about and x.paused_by_hand),
        'about_active', public.md_load(rp.about)) order by rp.created_at)
        from public.md_reports rp where rp.resolved_at is null), '[]'::jsonb));
end $$;

-- Delete my data: same as before, plus the renewal-pause case above
create or replace function public.md_delete_me()
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid();
begin
  -- a pause that's only about a missed renewal counts as good standing
  delete from public.md_mentors where user_id = uid and stage = 'paused' and coalesce(pause_note, '') like 'Renewal due%'
    and not exists (select 1 from public.md_reports where about = uid);
  update public.md_mentors set stage = 'removed', pause_note = 'deleted data while paused' where user_id = uid and stage = 'paused';
  delete from public.md_mentors where user_id = uid and stage in ('starter','full');
  delete from public.md_applications where user_id = uid
    and not exists (select 1 from public.md_mentors where user_id = uid and stage = 'removed');
  delete from public.md_matches where mentor_id = uid or mentee_id = uid;
  delete from public.md_requests where user_id = uid;
  delete from public.md_notes where about = uid
    and not exists (select 1 from public.md_mentors where user_id = uid)
    and not exists (select 1 from public.md_reports where about = uid);
  return public.md_state();
end $$;

revoke all on function public.md_apply(jsonb) from public, anon;
revoke all on function public.md_request(jsonb) from public, anon;
revoke all on function public.md_admin_close_request(uuid, text) from public, anon;
revoke all on function public.md_admin_mentor(uuid, text, text) from public, anon;
revoke all on function public.md_admin_resolve(bigint, text, text) from public, anon;
revoke all on function public.md_admin_state() from public, anon;
grant execute on function public.md_apply(jsonb) to authenticated;
grant execute on function public.md_request(jsonb) to authenticated;
grant execute on function public.md_admin_close_request(uuid, text) to authenticated;
grant execute on function public.md_admin_mentor(uuid, text, text) to authenticated;
grant execute on function public.md_admin_resolve(bigint, text, text) to authenticated;
grant execute on function public.md_admin_state() to authenticated;
revoke all on function public.md_delete_me() from public, anon;
grant execute on function public.md_delete_me() to authenticated;
