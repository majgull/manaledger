-- The devices of an account (Einstellungen → Geräte: which ones, which are online right now, when the
-- others were last seen). Each open app says "still here" once a minute (device_seen); online means
-- seen in the last two minutes. Only the account itself sees and changes its devices.
create table if not exists public.devices (
  user_id    uuid not null default auth.uid() references auth.users on delete cascade,
  id         uuid not null, -- made once by the app on this device (localStorage)
  name       text not null check (length(btrim(name)) between 1 and 60),
  platform   text check (length(platform) <= 120),
  created_at timestamptz not null default now(),
  last_seen  timestamptz not null default now(),
  primary key (user_id, id)
);
alter table public.devices enable row level security;
drop policy if exists "own devices" on public.devices;
create policy "own devices" on public.devices for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- "Still here": the device's row, made with a name the first time (the person can rename it later).
-- At most 20 devices per account (an old one can be removed in the app).
create or replace function public.device_seen(device uuid, default_name text, platform text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  update devices set last_seen = now(), platform = left(device_seen.platform, 120)
   where user_id = auth.uid() and id = device;
  if found then return; end if;
  if (select count(*) from devices where user_id = auth.uid()) >= 20 then return; end if;
  insert into devices (user_id, id, name, platform)
  values (auth.uid(), device, left(coalesce(nullif(btrim(default_name), ''), 'Gerät'), 60), left(device_seen.platform, 120))
  on conflict (user_id, id) do update set last_seen = now();
end $$;
revoke all on function public.device_seen(uuid, text, text) from public, anon;
grant execute on function public.device_seen(uuid, text, text) to authenticated;

-- @verify
do $$ begin
  assert (select relrowsecurity from pg_class where oid = 'public.devices'::regclass);
  perform public.device_seen('00000000-0000-0000-0000-000000000001', 'Test', 'test'); -- nobody signed in: nothing
  assert not exists (select 1 from public.devices where id = '00000000-0000-0000-0000-000000000001');
end $$;

-- @down
drop function if exists public.device_seen(uuid, text, text);
drop table if exists public.devices;
