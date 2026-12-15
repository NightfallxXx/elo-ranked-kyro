begin;
create or replace function public.kyro_realtime_member(topic text) returns boolean language sql stable security definer set search_path=public,pg_temp as $$ select exists(select 1 from public.ranked_matches m where 'kyro-ranked-v2:'||m.id::text=topic and auth.uid() in(m.player1,m.player2) and m.status in ('waiting','finished')); $$;
revoke all on function public.kyro_realtime_member(text) from public,anon;
grant execute on function public.kyro_realtime_member(text) to authenticated;
drop policy if exists kyro_rank_broadcast_read on realtime.messages;
drop policy if exists kyro_rank_broadcast_write on realtime.messages;
create policy kyro_rank_broadcast_read on realtime.messages for select to authenticated using (extension='broadcast' and public.kyro_realtime_member(realtime.topic()));
create policy kyro_rank_broadcast_write on realtime.messages for insert to authenticated with check (extension='broadcast' and public.kyro_realtime_member(realtime.topic()));
commit;