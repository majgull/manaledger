-- The owner's account sends more than the usual 5 reports an hour: 20 an hour and 60 a day, 60 answers
-- and 60 screenshots a day (and it doesn't use up the shared 50 a day). The account is found by its
-- nickname ("owner") and as the author of conversation 49, so no address or id goes into the repository.
insert into public.feedback_limits (user_id, reports_per_hour, reports_per_day, answers_per_day, uploads_per_day, why)
select p.user_id, 20, 60, 60, 60, 'owner'
  from public.profiles p
 where lower(btrim(p.nickname)) = 'owner'
   and exists (select 1 from public.feedback f where f.id = 49 and f.user_id = p.user_id)
on conflict (user_id) do update set reports_per_hour = 20, reports_per_day = 60, answers_per_day = 60,
  uploads_per_day = 60, why = 'owner';

-- @verify
do $$ begin
  -- A fresh database (local, tests) has no conversation 49; the live one must have found the account.
  assert (select count(*) from public.feedback_limits where why = 'owner') = 1
      or not exists (select 1 from public.feedback where id = 49),
    'the owner''s account was not found (nickname owner, author of conversation 49)';
end $$;

-- @down
delete from public.feedback_limits where why = 'owner';
