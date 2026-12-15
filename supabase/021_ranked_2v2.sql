begin;
create table if not exists public.team_queue(player_id uuid primary key references public.players(id) on delete cascade, seen timestamptz not null default now());
create table if not exists public.team_matches(id uuid primary key default gen_random_uuid(), members uuid[] not null check(cardinality(members)=4), seed integer not null, starts_at timestamptz not null, status text not null default 'waiting', distances integer[] not null default array[-1,-1,-1,-1], winner integer, finished_at timestamptz);
alter table public.players add column if not exists team_elo integer not null default 500;
alter table public.team_queue enable row level security;
alter table public.team_matches enable row level security;
revoke all on public.team_queue,public.team_matches from anon,authenticated;
grant select on public.team_matches to authenticated;
drop policy if exists team_member_read on public.team_matches;
create policy team_member_read on public.team_matches for select to authenticated using(auth.uid()=any(members));
create or replace function public.kyro_team_find() returns uuid language plpgsql security definer set search_path=public,pg_temp as $$
declare uid uuid:=auth.uid(); ids uuid[]; mid uuid;
begin
 if uid is null or not exists(select 1 from public.players where id=uid) then raise exception 'Profil requis'; end if;
 perform pg_advisory_xact_lock(17021);
 update public.team_matches set status='expired' where status='waiting' and starts_at<now()-interval '4 minutes';
 select id into mid from public.team_matches where status='waiting' and uid=any(members) limit 1;
 if mid is not null then return mid; end if;
 delete from public.team_queue where seen<now()-interval '30 seconds';
 insert into public.team_queue values(uid,now()) on conflict(player_id) do update set seen=excluded.seen;
 select array_agg(player_id order by team_elo,player_id) into ids from (select q.player_id,p.team_elo from public.team_queue q join public.players p on p.id=q.player_id where not exists(select 1 from public.team_matches m where m.status='waiting' and q.player_id=any(m.members)) order by q.seen limit 4) a;
 if cardinality(ids) is distinct from 4 then return null; end if;
 insert into public.team_matches(members,seed,starts_at) values(array[ids[1],ids[4],ids[2],ids[3]],floor(random()*2147483647)::integer,now()+interval '10 seconds') returning id into mid;
 delete from public.team_queue where player_id=any(ids);
 if uid=any(ids) then return mid; end if; return null;
end $$;
create or replace function public.kyro_team_cancel() returns void language plpgsql security definer set search_path=public,pg_temp as $$ begin perform pg_advisory_xact_lock(17021); delete from public.team_queue where player_id=auth.uid(); end $$;
create or replace function public.kyro_team_submit(p_id uuid,p_distance integer) returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare m public.team_matches%rowtype; i integer; a integer; b integer;
begin
 select * into m from public.team_matches where id=p_id for update;
 if not found or auth.uid() is null or not(auth.uid()=any(m.members)) then raise exception 'Match inaccessible'; end if;
 if m.status<>'waiting' then return; end if;
 if now()<m.starts_at or now()>m.starts_at+interval '4 minutes' or p_distance is null or p_distance<0 or p_distance>3500 or p_distance>29*extract(epoch from now()-m.starts_at)+60 then raise exception 'Distance invalide'; end if;
 i:=array_position(m.members,auth.uid()); if m.distances[i]>=0 then return; end if;
 m.distances[i]:=p_distance;
 if -1=any(m.distances) then update public.team_matches set distances=m.distances where id=p_id; return; end if;
 a:=m.distances[1]+m.distances[2]; b:=m.distances[3]+m.distances[4];
 m.winner:=case when a>b then 1 when b>a then 2 else 0 end;
 perform id from public.players where id=any(m.members) order by id for update;
 if m.winner<>0 then update public.players set team_elo=greatest(0,team_elo+case when (array_position(m.members,id)<=2 and m.winner=1) or (array_position(m.members,id)>2 and m.winner=2) then 16 else -16 end) where id=any(m.members); end if;
 update public.team_matches set distances=m.distances,winner=m.winner,status='finished',finished_at=now() where id=p_id;
end $$;
revoke all on function public.kyro_team_find(),public.kyro_team_cancel(),public.kyro_team_submit(uuid,integer) from public,anon;
grant execute on function public.kyro_team_find(),public.kyro_team_cancel(),public.kyro_team_submit(uuid,integer) to authenticated;
commit;
