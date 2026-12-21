-- 10_outbreak_confidence.sql
-- Outbreak alerts now ignore low-confidence scans (below 70%), the same threshold the app
-- uses for "Not sure, retake". A weak guess should not help raise an outbreak alert.
-- Same function signature as 07_district.sql, so the dashboard needs no change.
-- Run once in Supabase: SQL Editor > New query > paste > Run.

create or replace function public.outbreak_alerts(
  min_scans int default 3, radius_km double precision default 1.0, window_days int default 14)
returns table (kind text, label text, center_lat double precision, center_lng double precision,
               scan_count bigint, area text, district text, state text,
               first_seen timestamptz, last_seen timestamptz)
language sql stable security invoker set search_path = public as $$
  with recent as (
    select * from scans
    where label <> 'Normal' and scanned_at >= now() - make_interval(days => window_days)
      and confidence >= 0.7::real   -- same as the app's "Not sure, retake" threshold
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
