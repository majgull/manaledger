-- Friends-only sign-up: a new account needs an invite code.
-- Signed-in users create single-use codes in the app ("Freund einladen").
-- To make a code by hand (e.g. the very first one):
--   insert into public.invites (code, uses_left, note) values ('MEINCODE', 5, 'für die Runde');

create table if not exists public.invites (
  code       text primary key default upper(substr(md5(random()::text || clock_timestamp()::text), 1, 8)),
  created_by uuid references auth.users on delete set null,
  note       text,
  uses_left  int not null default 1 check (uses_left >= 0),
  used_by    uuid[] not null default '{}',
  created_at timestamptz not null default now()
);
alter table public.invites enable row level security;
drop policy if exists "see own invites" on public.invites;
create policy "see own invites" on public.invites for select using (created_by = auth.uid());

-- Called by the app; at most 10 unused codes per person.
create or replace function public.create_invite() returns text
language plpgsql security definer set search_path = public as $$
declare c text;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if (select count(*) from invites where created_by = auth.uid() and uses_left > 0) >= 10 then
    raise exception 'too many open invites';
  end if;
  insert into invites (created_by) values (auth.uid()) returning code into c;
  return c;
end $$;
revoke all on function public.create_invite() from public, anon;
grant execute on function public.create_invite() to authenticated;

-- Runs inside Supabase's sign-up: no valid code, no account.
create or replace function public.check_invite() returns trigger
language plpgsql security definer set search_path = public as $$
declare c text := upper(trim(coalesce(new.raw_user_meta_data ->> 'invite', '')));
begin
  update invites set uses_left = uses_left - 1, used_by = used_by || new.id
   where code = c and uses_left > 0;
  if not found then
    raise exception 'INVITE_INVALID';
  end if;
  return new;
end $$;

drop trigger if exists check_invite on auth.users;
create trigger check_invite before insert on auth.users
  for each row execute function public.check_invite();
