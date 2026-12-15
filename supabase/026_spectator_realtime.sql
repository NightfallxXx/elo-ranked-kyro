begin;
create or replace function public.kyro_watch_allowed(topic text,writing boolean) returns boolean language sql stable security definer set search_path=public,pg_temp as $$
select auth.uid() is not null and exists(select 1 from public.ranked_matches m where 'kyro-watch:'||m.id::text=topic and m.status='waiting' and (not writing or auth.uid() in(m.player1,m.player2)));
$$;
revoke all on function public.kyro_watch_allowed(text,boolean) from public,anon;
grant execute on function public.kyro_watch_allowed(text,boolean) to authenticated;
drop policy if exists kyro_watch_read on realtime.messages;
drop policy if exists kyro_watch_write on realtime.messages;
create policy kyro_watch_read on realtime.messages for select to authenticated using(extension='broadcast' and public.kyro_watch_allowed(realtime.topic(),false));
create policy kyro_watch_write on realtime.messages for insert to authenticated with check(extension='broadcast' and public.kyro_watch_allowed(realtime.topic(),true));
commit;