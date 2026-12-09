-- Faith meetups: let the events table accept kind = 'faith'.
-- NOT APPLIED. Run this once, right before the faith type goes live.
-- The table has two copies of the same kind check; both are replaced.
begin;
alter table public.events drop constraint if exists events_kind_check;
alter table public.events drop constraint if exists events_kind_ok;
alter table public.events add constraint events_kind_ok check (kind = any (array[
  'poker','fishing','kayaking','climbing','biking','gaming','drinks','camping',
  'sports','cars','workout','cookout','faith','other']));
commit;
