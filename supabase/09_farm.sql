-- PaddyNet: where the farm is, picked in the app Profile (State > District > Granary area).
-- Run once in Supabase > SQL Editor, after 01 to 08. Safe to run again.
--
-- farm_state / farm_district: Malay spelling from the app's list (e.g. 'Kedah', 'Kota Setar').
--   Perlis and the Federal Territories have no districts, so the district repeats the state name.
-- farm_granary: one of 10 granary area codes used in DOSM paddy statistics, or null.
-- This is where the farm is (from Profile). district/state from 07 is where the scan was made.
-- "area" now only holds the optional farm or village name.

alter table public.scans add column if not exists farm_state text check (char_length(farm_state) <= 40);
alter table public.scans add column if not exists farm_district text check (char_length(farm_district) <= 80);
-- No fixed list check on the granary code, so a new code from a later app version can't block uploads.
alter table public.scans add column if not exists farm_granary text check (char_length(farm_granary) <= 40);

-- Same as 07, plus the farm columns.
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
                                 feedback, true_label, feedback_at, district, state, location_mode,
                                 farm_state, farm_district, farm_granary)
  select r.id, r.device_id, r.label, r.confidence, r.probabilities, coalesce(r.used_tta, false),
         r.inference_ms, r.scanned_at, r.area, r.latitude, r.longitude, r.app_version, r.model_version,
         r.feedback, case when r.feedback = 'wrong' then r.true_label end, r.feedback_at,
         nullif(btrim(r.district), ''), nullif(btrim(r.state), ''), r.location_mode,
         nullif(btrim(r.farm_state), ''), nullif(btrim(r.farm_district), ''), r.farm_granary
  from jsonb_to_recordset(scans) as r(
    id uuid, device_id uuid, label text, confidence real, probabilities real[], used_tta boolean,
    inference_ms integer, scanned_at timestamptz, area text, latitude double precision,
    longitude double precision, app_version text, model_version text,
    feedback text, true_label text, feedback_at timestamptz,
    district text, state text, location_mode text,
    farm_state text, farm_district text, farm_granary text)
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
