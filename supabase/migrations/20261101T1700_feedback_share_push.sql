-- Feedback inbox, part 2 (after supabase/feedback-inbox.sql):
--   * Sharing more data when the agent asks: a reply containing [[teilen:sammlung]] or
--     [[teilen:deck:<Name>]] shows a "Ja, teilen" button in the app. The data (no prices)
--     lands in feedback_shares; feedback-share.yml attaches it to the issue for the agent.
--   * Phone notifications for new replies: the app stores a Web Push subscription;
--     feedback-sync.yml sends the push (GitHub secret VAPID_PRIVATE_KEY).

-- ---------------------------------------------------------------------------
-- Shares

create table if not exists public.feedback_shares (
  id          bigint generated always as identity primary key,
  feedback_id bigint not null references public.feedback on delete cascade,
  created_at  timestamptz not null default now(),
  scope       text not null check (length(scope) between 1 and 200),
  data        jsonb not null check (pg_column_size(data) <= 3000000)
);
alter table public.feedback_shares enable row level security;
drop policy if exists "share own data" on public.feedback_shares;
create policy "share own data" on public.feedback_shares for insert to authenticated
  with check (exists (select 1 from public.feedback f where f.id = feedback_id and f.user_id = auth.uid()));

-- At most 10 shares a day per person.
create or replace function public.feedback_share_limit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from feedback_shares s join feedback f on f.id = s.feedback_id
       where f.user_id = auth.uid() and s.created_at > now() - interval '1 day') >= 10 then
    raise exception 'FEEDBACK_RATE_LIMIT';
  end if;
  return new;
end $$;
revoke all on function public.feedback_share_limit() from public, anon, authenticated;
drop trigger if exists feedback_share_limit on public.feedback_shares;
create trigger feedback_share_limit before insert on public.feedback_shares
  for each row execute function public.feedback_share_limit();

create or replace function public.feedback_share_to_github() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare issue int;
begin
  select issue_number into issue from feedback where id = new.feedback_id;
  if issue is not null then
    perform public.github_dispatch('feedback-share.yml', jsonb_build_object('share_id', new.id::text, 'issue', issue::text));
  end if;
  return new;
end $$;
revoke all on function public.feedback_share_to_github() from public, anon, authenticated;
drop trigger if exists feedback_share_to_github on public.feedback_shares;
create trigger feedback_share_to_github after insert on public.feedback_shares
  for each row execute function public.feedback_share_to_github();

create or replace function public.agent_share(secret text, share bigint)
returns table (scope text, data jsonb)
language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  return query select s.scope, s.data from feedback_shares s where s.id = share;
end $$;
revoke all on function public.agent_share(text, bigint) from public, authenticated;
grant execute on function public.agent_share(text, bigint) to anon;

-- ---------------------------------------------------------------------------
-- Push subscriptions

create table if not exists public.push_subscriptions (
  endpoint   text primary key check (endpoint like 'https://%' and length(endpoint) < 1000),
  user_id    uuid not null default auth.uid() references auth.users on delete cascade,
  p256dh     text not null check (length(p256dh) < 200),
  auth       text not null check (length(auth) < 100),
  created_at timestamptz not null default now()
);
alter table public.push_subscriptions enable row level security;
drop policy if exists "own push subscriptions" on public.push_subscriptions;
create policy "own push subscriptions" on public.push_subscriptions for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create or replace function public.agent_push_targets(secret text, issue int)
returns table (endpoint text, p256dh text, auth text)
language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  return query select p.endpoint, p.p256dh, p.auth from push_subscriptions p
    join feedback f on f.user_id = p.user_id where f.issue_number = issue;
end $$;

create or replace function public.agent_push_gone(secret text, gone text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.agent_ok(secret) then raise exception 'forbidden'; end if;
  delete from push_subscriptions where endpoint = gone;
end $$;
revoke all on function public.agent_push_targets(text, int), public.agent_push_gone(text, text) from public, authenticated;
grant execute on function public.agent_push_targets(text, int), public.agent_push_gone(text, text) to anon;

-- ---------------------------------------------------------------------------
-- Tidy: shares go after 30 days, like screenshots.

create or replace function public.feedback_tidy() returns void
language sql security definer set search_path = public as $$
  update feedback set screenshot = null, snapshot = null
   where created_at < now() - interval '30 days' and (screenshot is not null or snapshot is not null);
  delete from feedback_shares where created_at < now() - interval '30 days';
  delete from agent_fires where at < now() - interval '30 days';
$$;
revoke all on function public.feedback_tidy() from public, anon, authenticated;

-- @verify
do $$ begin
  assert to_regclass('public.feedback_shares') is not null, 'feedback_shares missing';
  assert to_regclass('public.push_subscriptions') is not null, 'push_subscriptions missing';
  assert (select relrowsecurity from pg_class where oid = 'public.feedback_shares'::regclass), 'feedback_shares without RLS';
  assert (select relrowsecurity from pg_class where oid = 'public.push_subscriptions'::regclass), 'push_subscriptions without RLS';
  assert exists (select 1 from pg_trigger where tgname = 'feedback_share_to_github'), 'share trigger missing';
  assert to_regprocedure('public.agent_push_targets(text,int)') is not null, 'agent_push_targets missing';
end $$;

-- @down
drop trigger if exists feedback_share_to_github on public.feedback_shares;
drop trigger if exists feedback_share_limit on public.feedback_shares;
drop function if exists public.feedback_share_to_github();
drop function if exists public.feedback_share_limit();
drop function if exists public.agent_share(text, bigint);
drop function if exists public.agent_push_targets(text, int);
drop function if exists public.agent_push_gone(text, text);
drop table if exists public.feedback_shares;
drop table if exists public.push_subscriptions;
create or replace function public.feedback_tidy() returns void
language sql security definer set search_path = public as $$
  update feedback set screenshot = null, snapshot = null
   where created_at < now() - interval '30 days' and (screenshot is not null or snapshot is not null);
  delete from agent_fires where at < now() - interval '30 days';
$$;
revoke all on function public.feedback_tidy() from public, anon, authenticated;
