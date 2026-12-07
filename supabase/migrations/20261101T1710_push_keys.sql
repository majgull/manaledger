-- Phone notification keys (Web Push / VAPID). migrate.yml creates them once and stores them in the
-- vault, so nobody has to see or copy the private key. The app reads the public key; the
-- notification step in feedback-sync.yml reads the private one with the agent secret.
create or replace function public.push_public_key() returns text
language sql stable security definer set search_path = public as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'vapid_public_key'
$$;
revoke all on function public.push_public_key() from public;
grant execute on function public.push_public_key() to anon, authenticated;

create or replace function public.agent_push_key(secret text) returns text
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  return (select decrypted_secret from vault.decrypted_secrets where name = 'vapid_private_key');
end $$;

create or replace function public.agent_set_push_keys(secret text, pub text, priv text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  if exists (select 1 from vault.secrets where name = 'vapid_public_key') then return false; end if; -- set once
  perform vault.create_secret(priv, 'vapid_private_key');
  perform vault.create_secret(pub, 'vapid_public_key');
  return true;
end $$;
revoke all on function public.agent_push_key(text), public.agent_set_push_keys(text, text, text) from public, authenticated;
grant execute on function public.agent_push_key(text), public.agent_set_push_keys(text, text, text) to anon;

-- @verify
do $$ begin
  assert to_regprocedure('public.push_public_key()') is not null;
  assert to_regprocedure('public.agent_push_key(text)') is not null;
  assert to_regprocedure('public.agent_set_push_keys(text,text,text)') is not null;
end $$;

-- @down
drop function if exists public.push_public_key();
drop function if exists public.agent_push_key(text);
drop function if exists public.agent_set_push_keys(text, text, text);
