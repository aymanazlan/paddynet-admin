-- PaddyNet: location setting in the app (Off / Area only / Precise) and district outbreak alerts.
-- Run once in Supabase > SQL Editor, after 01 to 06. Safe to run again.
--
-- What the phone sends per scan:
--   location_mode  'off' | 'area' | 'precise'
--   district/state from the phone's map lookup (for 'area' and 'precise'), e.g. 'Kuala Muda', 'Kedah'
--   latitude/longitude only for 'precise' (rounded to about 100 m)
-- Older scans have no district and no location_mode.

alter table public.scans add column if not exists district text check (char_length(district) <= 80);
alter table public.scans add column if not exists state text check (char_length(state) <= 80);
alter table public.scans add column if not exists location_mode text
  check (location_mode in ('off', 'area', 'precise'));

-- Same as 05, plus district, state and location_mode.
create or replace function public.submit_scans(scans jsonb)
returns integer
language plpgsql security definer set search_path = public as $$
declare
  changed integer;
begin
  if jsonb_typeof(scans) <> 'array' or jsonb_array_length(scans) > 100 then
    raise exception 'scans must be an array of at most 100 items';
  end if;

  insert into public.scans as s (id, device_id, label, confidence, probabilities, used_tta, inference_ms,
                                 scanned_at, area, latitude, longitude, app_version, model_version,
                                 feedback, true_label, feedback_at, district, state, location_mode)
  select r.id, r.device_id, r.label, r.confidence, r.probabilities, coalesce(r.used_tta, false),
         r.inference_ms, r.scanned_at, r.area, r.latitude, r.longitude, r.app_version, r.model_version,
         r.feedback, case when r.feedback = 'wrong' then r.true_label end, r.feedback_at,
         nullif(btrim(r.district), ''), nullif(btrim(r.state), ''), r.location_mode
  from jsonb_to_recordset(scans) as r(
    id uuid, device_id uuid, label text, confidence real, probabilities real[], used_tta boolean,
    inference_ms integer, scanned_at timestamptz, area text, latitude double precision,
    longitude double precision, app_version text, model_version text,
    feedback text, true_label text, feedback_at timestamptz,
    district text, state text, location_mode text)
  on conflict (id) do update
    set feedback = excluded.feedback,
        true_label = excluded.true_label,
        feedback_at = excluded.feedback_at
    -- only the phone that made the scan can answer for it, and only when there is an answer
    where s.device_id = excluded.device_id and excluded.feedback is not null;

  get diagnostics changed = row_count;
  return changed;
end;
$$;

revoke all on function public.submit_scans(jsonb) from public;
grant execute on function public.submit_scans(jsonb) to anon, authenticated;

-- Outbreak alerts, same rules as the app:
--   circle:   3+ scans of the same disease (not Normal) within 1 km of a scan, in the last 14 days
--   district: 3+ scans of the same disease in the same district + state in the last 14 days,
--             skipped when a circle of that disease is already centred in that district
-- The return columns change, so the old function is dropped first.
drop function if exists public.outbreak_alerts(int, double precision, int);

create function public.outbreak_alerts(
  min_scans int default 3, radius_km double precision default 1.0, window_days int default 14)
returns table (kind text, label text, center_lat double precision, center_lng double precision,
               scan_count bigint, area text, district text, state text,
               first_seen timestamptz, last_seen timestamptz)
language sql stable security invoker set search_path = public as $$
  with recent as (
    select * from scans
    where label <> 'Normal' and scanned_at >= now() - make_interval(days => window_days)
  ),
  located as (
    select * from recent where latitude is not null and longitude is not null
  ),
  clusters as (
    select c.id, c.label, c.latitude as center_lat, c.longitude as center_lng,
           c.district, c.state,
           count(*) as scan_count,
           mode() within group (order by o.area) as area,
           min(o.scanned_at) as first_seen, max(o.scanned_at) as last_seen
    from located c
    join located o on o.label = c.label
      and 2 * 6371 * asin(sqrt(
            power(sin(radians(o.latitude - c.latitude) / 2), 2) +
            cos(radians(c.latitude)) * cos(radians(o.latitude)) *
            power(sin(radians(o.longitude - c.longitude) / 2), 2))) <= radius_km
    group by c.id, c.label, c.latitude, c.longitude, c.district, c.state
    having count(*) >= min_scans
  ),
  ranked as (   -- keep the biggest cluster per disease and roughly per 2 km grid cell
    select *, row_number() over (
      partition by label, round(center_lat::numeric * 50), round(center_lng::numeric * 50)
      order by scan_count desc, last_seen desc) as rn
    from clusters
  ),
  circles as (
    select * from ranked where rn = 1
  ),
  districts as (
    select r.label,
           lower(r.district) as d_key, lower(coalesce(r.state, '')) as s_key,
           mode() within group (order by r.district) as district,
           mode() within group (order by r.state) as state,
           mode() within group (order by r.area) as area,
           count(*) as scan_count,
           min(r.scanned_at) as first_seen, max(r.scanned_at) as last_seen
    from recent r
    where r.district is not null
    group by r.label, lower(r.district), lower(coalesce(r.state, ''))
    having count(*) >= min_scans
  )
  select 'circle', label, center_lat, center_lng, scan_count, area, district, state, first_seen, last_seen
  from circles
  union all
  select 'district', d.label, null, null, d.scan_count, d.area, d.district, d.state, d.first_seen, d.last_seen
  from districts d
  where not exists (
    select 1 from circles c
    where c.label = d.label and lower(c.district) = d.d_key and lower(coalesce(c.state, '')) = d.s_key)
  order by scan_count desc, last_seen desc;
$$;
grant execute on function public.outbreak_alerts(int, double precision, int) to authenticated;
