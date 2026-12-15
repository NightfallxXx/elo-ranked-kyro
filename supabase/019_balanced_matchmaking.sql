begin;
alter table public.matchmaking_queue add column if not exists last_seen timestamptz not null default now();
create or replace function public.kyro_find_match() returns uuid
language plpgsql security definer set search_path=public,pg_temp as $$
declare uid uuid:=auth.uid(); me public.players%rowtype; opponent uuid; mid uuid; joined timestamptz; t timestamptz; gap integer;
begin
 if uid is null then raise exception 'Connexion requise'; end if;
 perform pg_advisory_xact_lock(17001);
 t:=clock_timestamp();
 select * into me from public.players where id=uid;
 if not found then raise exception 'Profil requis'; end if;
 select id into mid from public.ranked_matches where status='waiting' and uid in (player1,player2) order by created_at desc limit 1;
 if mid is not null then return mid; end if;
 delete from public.matchmaking_queue where last_seen<t-interval '60 seconds';
 insert into public.matchmaking_queue(player_id,joined_at,last_seen) values(uid,t,t)
 on conflict(player_id) do update set last_seen=excluded.last_seen returning joined_at into joined;
 gap:=least(600,100+50*floor(extract(epoch from (t-joined))/15)::integer);
 select q.player_id into opponent from public.matchmaking_queue q join public.players p on p.id=q.player_id
 where q.player_id<>uid and not exists(select 1 from public.ranked_matches m where m.status='waiting' and q.player_id in (m.player1,m.player2))
 and abs(p.elo-me.elo)<=least(gap,least(600,100+50*floor(extract(epoch from (t-q.joined_at))/15)::integer),case when me.wins+me.losses<5 or p.wins+p.losses<5 then 200 else 600 end)
 order by abs(p.elo-me.elo),q.joined_at,q.player_id limit 1;
 if opponent is null then return null; end if;
 insert into public.ranked_matches(player1,player2,map,seed,status) values(uid,opponent,(array['snow','forest','farm'])[1+floor(random()*3)::integer],floor(random()*2147483647)::integer,'waiting') returning id into mid;
 delete from public.matchmaking_queue where player_id in (uid,opponent);
 return mid;
end $$;
revoke all on function public.kyro_find_match() from public,anon;
grant execute on function public.kyro_find_match() to authenticated;
commit;
