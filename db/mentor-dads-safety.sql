-- Mentor Dads safety fixes (gaps 2, 10, 11, 12 and 13 in the vetting SOP). Applied Dec 15, 2026
-- (migration mentor_dads_safety). Same privacy model as mentor-dads.sql: RLS on, no grants,
-- everything through admin-checked security-definer functions.
--   gap 2  : Pause can also end his matches; an admin can end one match; "end all" for a paused mentor
--   gap 10 : every pause, resume, removal, promotion, ended match and report decision can carry a
--            note and is written to md_notes (admins only)
--   gap 11 : admin state includes emails in Requests, Mentors, Matches, Reports and Check-ins
--   gap 12 : admin state lists each match's check-ins, so unanswered and overdue ones show
--   gap 13 : md_mentors.paused_by_hand keeps a hand pause through Dismiss/Resume on a report,
--            and an admin can end the starter period anyway with a note

alter table public.md_mentors add column if not exists paused_by_hand boolean not null default false;
alter table public.md_reports add column if not exists decision_note text check (char_length(decision_note) <= 500);

create table if not exists public.md_notes (
  id bigint generated always as identity primary key,
  about uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('pause','resume','remove','promote','renew','end_match','report')),
  body text check (char_length(body) <= 500),
  by_user uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists md_notes_about on public.md_notes(about, created_at desc);
alter table public.md_notes enable row level security;
revoke all on public.md_notes from anon, authenticated;

create or replace function public.md_log(p_about uuid, p_kind text, p_body text, p_by uuid)
returns void language sql security definer set search_path = public as $$
  insert into public.md_notes (about, kind, body, by_user)
  values (p_about, p_kind, nullif(left(btrim(coalesce(p_body, '')), 500), ''), p_by)
$$;
revoke all on function public.md_log(uuid, text, text, uuid) from public, anon, authenticated;

-- ends every active match a mentor has, and closes the requests behind them
create or replace function public.md_end_all(p_mentor uuid, p_by uuid)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  with e as (update public.md_matches set status = 'ended', ended_at = now(), ended_by = p_by
             where mentor_id = p_mentor and status = 'active' returning request_id)
  update public.md_requests set status = 'closed' where id in (select request_id from e);
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.md_end_all(uuid, uuid) from public, anon, authenticated;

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
    hit := found; if hit then perform public.md_log(p_user, 'renew', note, aid); end if;
  elsif p_action = 'remove' then
    update public.md_mentors set stage = 'removed', paused_by_hand = false, pause_note = coalesce(note, 'removed by an admin') where user_id = p_user;
    hit := found;
    if hit then perform public.md_end_all(p_user, aid); perform public.md_log(p_user, 'remove', note, aid); end if;
  else raise exception 'bad action' using errcode = '22023'; end if;
  if not coalesce(hit, false) then raise exception 'not found' using errcode = 'P0002'; end if;
  return public.md_admin_state();
end $$;

create or replace function public.md_admin_end_match(p_match uuid, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare aid uuid := public.md_admin(); m public.md_matches;
begin
  update public.md_matches set status = 'ended', ended_at = now(), ended_by = aid
  where id = p_match and status = 'active' returning * into m;
  if not found then raise exception 'not found' using errcode = 'P0002'; end if;
  update public.md_requests set status = 'closed' where id = m.request_id;
  perform public.md_log(m.mentor_id, 'end_match', concat_ws(' · ', 'ended match with ' || public.md_name(m.mentee_id), nullif(btrim(coalesce(p_note, '')), '')), aid);
  return public.md_admin_state();
end $$;

drop function if exists public.md_admin_resolve(bigint, text);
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
        'suggest', coalesce((select jsonb_agg(s order by (s ->> 'score')::int desc) from (
            select jsonb_build_object('user_id', mt.user_id, 'name', public.md_name(mt.user_id), 'stage', mt.stage,
                     'load', public.md_load(mt.user_id), 'max_load', mt.max_load, 'zone', mt.zone,
                     'overdue', mt.renew_by < public.md_today(),
                     'score', (select count(*) from unnest(r.topics) t where t = any(mt.roads)) * 10 + case when mt.zone = r.zone then 5 else 0 end) s
            from public.md_mentors mt
            where mt.stage in ('starter','full') and mt.user_id <> r.user_id and public.md_load(mt.user_id) < mt.max_load
            limit 20) q), '[]'::jsonb))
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

-- Delete my data: notes go with a mentor in good standing, and stay with a paused or removed
-- record or with any report about him (the same rule the reports follow)
create or replace function public.md_delete_me()
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := public.md_uid();
begin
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

revoke all on function public.md_admin_mentor(uuid, text, text) from public, anon;
revoke all on function public.md_admin_end_match(uuid, text) from public, anon;
revoke all on function public.md_admin_resolve(bigint, text, text) from public, anon;
revoke all on function public.md_admin_state() from public, anon;
revoke all on function public.md_delete_me() from public, anon;
grant execute on function public.md_admin_mentor(uuid, text, text) to authenticated;
grant execute on function public.md_admin_end_match(uuid, text) to authenticated;
grant execute on function public.md_admin_resolve(bigint, text, text) to authenticated;
grant execute on function public.md_admin_state() to authenticated;
grant execute on function public.md_delete_me() to authenticated;
