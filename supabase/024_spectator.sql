begin;
create table if not exists public.kyro_spectator_frames(match_id uuid references public.ranked_matches(id) on delete cascade,player_id uuid references public.players(id) on delete cascade,frame jsonb not null,seen_at timestamptz not null default now(),primary key(match_id,player_id));
alter table public.kyro_spectator_frames enable row level security;
revoke all on public.kyro_spectator_frames from public,anon,authenticated;
create or replace function public.kyro_spectator_publish(p_match uuid,p_frame jsonb) returns void language plpgsql security definer set search_path=public,pg_temp as $$
begin
if auth.uid() is null or not exists(select 1 from public.ranked_matches where id=p_match and auth.uid() in(player1,player2) and status='waiting') then return; end if;
if octet_length(p_frame::text)>4000 then return; end if;
insert into public.kyro_spectator_frames values(p_match,auth.uid(),p_frame,now()) on conflict(match_id,player_id) do update set frame=excluded.frame,seen_at=excluded.seen_at where kyro_spectator_frames.seen_at<now()-interval '900 milliseconds';
end;$$;
create or replace function public.kyro_spectator_list() returns jsonb language sql stable security definer set search_path=public,pg_temp as $$
select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) from (select m.id,m.map,a.username as name1,b.username as name2,m.player1,m.player2 from public.ranked_matches m join public.players a on a.id=m.player1 join public.players b on b.id=m.player2 where auth.uid() is not null and m.status='waiting' and exists(select 1 from public.kyro_spectator_frames f where f.match_id=m.id and f.seen_at>now()-interval '12 seconds') order by m.created_at desc limit 30)t;
$$;
create or replace function public.kyro_spectator_watch(p_match uuid) returns jsonb language sql stable security definer set search_path=public,pg_temp as $$
select coalesce(jsonb_agg(jsonb_build_object('player_id',f.player_id,'frame',f.frame)),'[]'::jsonb) from public.kyro_spectator_frames f join public.ranked_matches m on m.id=f.match_id where auth.uid() is not null and m.id=p_match and m.status='waiting' and f.seen_at>now()-interval '12 seconds';
$$;
revoke all on function public.kyro_spectator_publish(uuid,jsonb),public.kyro_spectator_list(),public.kyro_spectator_watch(uuid) from public,anon;
grant execute on function public.kyro_spectator_publish(uuid,jsonb),public.kyro_spectator_list(),public.kyro_spectator_watch(uuid) to authenticated;
commit;
notify pgrst,'reload schema';