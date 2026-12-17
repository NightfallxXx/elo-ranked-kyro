begin;
-- PRO is a permanent 1v1 tier. Its order is independent of ELO.
lock table public.ranked_matches in share row exclusive mode;
lock table public.players in share row exclusive mode;
create table if not exists public.kyro_pro_ladder(
 player_id uuid primary key references public.players(id) on delete cascade,
 place bigint not null check(place>=1),
 entry_elo integer not null default 4000,
 joined_at timestamptz not null default transaction_timestamp(),
 constraint kyro_pro_place_unique unique(place) deferrable initially deferred
);
alter table public.kyro_pro_ladder enable row level security;
revoke all on table public.kyro_pro_ladder from public,anon,authenticated;
grant select on table public.kyro_pro_ladder to authenticated;
drop policy if exists kyro_pro_ladder_read on public.kyro_pro_ladder;
create policy kyro_pro_ladder_read on public.kyro_pro_ladder for select to authenticated using(true);
-- Seed existing PROs in their original ELO order, without resetting the ladder on reruns.
insert into public.kyro_pro_ladder(player_id,place,entry_elo)
select p.id,(select coalesce(max(place),0) from public.kyro_pro_ladder)
       +row_number() over(order by p.elo desc,p.id),p.elo
from public.players p where p.elo>=4000
and not exists(select 1 from public.kyro_pro_ladder l where l.player_id=p.id);
update public.players set elo=4000 where elo>4000;
alter table public.ranked_matches
 add column if not exists pro_before1 bigint,add column if not exists pro_after1 bigint,
 add column if not exists pro_before2 bigint,add column if not exists pro_after2 bigint;

-- Never let a PRO drop back to elite, even on an abandonment or admin ELO edit.
create or replace function public.kyro_pro_elo_floor() returns trigger
language plpgsql security definer set search_path=public,pg_temp as $$
begin
 if new.elo>=4000 then new.elo:=4000;
 elsif tg_op='UPDATE' then
  if old.elo>=4000 then new.elo:=4000; end if;
 end if;
 return new;
end $$;
drop trigger if exists kyro_pro_elo_floor on public.players;
create trigger kyro_pro_elo_floor before insert or update of elo on public.players
for each row execute function public.kyro_pro_elo_floor();

-- Newly promoted players enter at the bottom, and keep their entry forever.
create or replace function public.kyro_pro_enrol() returns trigger
language plpgsql security definer set search_path=public,pg_temp as $$
begin
 if new.elo<4000 or exists(select 1 from public.kyro_pro_ladder where player_id=new.id) then return new; end if;
 perform pg_advisory_xact_lock(17031);
 if not exists(select 1 from public.kyro_pro_ladder where player_id=new.id) then
  insert into public.kyro_pro_ladder(player_id,place)
  select new.id,coalesce(max(place),0)+1 from public.kyro_pro_ladder;
 end if;
 return new;
end $$;
drop trigger if exists kyro_pro_enrol on public.players;
create trigger kyro_pro_enrol after insert or update of elo on public.players
for each row execute function public.kyro_pro_enrol();

-- Positional gains decrease towards the summit. Defeats use the same scale.
create or replace function public.kyro_pro_step(p_place bigint) returns integer
language sql immutable set search_path=public,pg_temp as $$
select case when p_place>100 then 10 when p_place>50 then 5 when p_place>10 then 3 else 1 end
$$;

-- Move exactly within the ordered ladder, shifting the other players in the interval.
-- Called only by the match trigger under the shared transaction lock.
create or replace function public.kyro_pro_move(p_player uuid,p_target bigint) returns void
language plpgsql security definer set search_path=public,pg_temp as $$
declare current_place bigint; target_place bigint; last_place bigint;
begin
 select place into current_place from public.kyro_pro_ladder where player_id=p_player;
 if not found or p_target is null then return; end if;
 select max(place) into last_place from public.kyro_pro_ladder;
 target_place:=greatest(1,least(last_place,p_target));
 if target_place=current_place then return; end if;
 update public.kyro_pro_ladder set place=case
  when player_id=p_player then target_place
  when target_place<current_place then place+1
  else place-1 end
 where place between least(current_place,target_place) and greatest(current_place,target_place);
end $$;

-- Record the exact positions in the validated match itself, once and atomically.
-- Applies to scored 1v1 and abandonment. Separate team_elo stays untouched.
create or replace function public.kyro_pro_match_result() returns trigger
language plpgsql security definer set search_path=public,pg_temp as $$
declare loser uuid; win_before bigint; lose_before bigint;
begin
 if new.status is distinct from 'finished' or old.status is distinct from 'waiting'
 or new.winner is null or new.winner not in (new.player1,new.player2) then return new; end if;
 if not exists(select 1 from public.kyro_pro_ladder where player_id in (new.player1,new.player2)) then return new; end if;
 perform pg_advisory_xact_lock(17031);
 loser:=case when new.winner=new.player1 then new.player2 else new.player1 end;
 -- A freshly promoted player has no prior PRO position in this match.
 select place into new.pro_before1 from public.kyro_pro_ladder
  where player_id=new.player1 and joined_at<transaction_timestamp();
 select place into new.pro_before2 from public.kyro_pro_ladder
  where player_id=new.player2 and joined_at<transaction_timestamp();
 win_before:=case when new.winner=new.player1 then new.pro_before1 else new.pro_before2 end;
 lose_before:=case when loser=new.player1 then new.pro_before1 else new.pro_before2 end;
 -- Loss first, then target the winner's intended absolute position.
 if lose_before is not null then
  perform public.kyro_pro_move(loser,lose_before+public.kyro_pro_step(lose_before));
 end if;
 if win_before is not null then
  perform public.kyro_pro_move(new.winner,greatest(1,win_before-public.kyro_pro_step(win_before)));
 end if;
 select place into new.pro_after1 from public.kyro_pro_ladder where player_id=new.player1;
 select place into new.pro_after2 from public.kyro_pro_ladder where player_id=new.player2;
 if new.pro_before1 is not null then new.elo_delta1:=0; end if;
 if new.pro_before2 is not null then new.elo_delta2:=0; end if;
 return new;
end $$;
drop trigger if exists kyro_pro_match_result on public.ranked_matches;
create trigger kyro_pro_match_result before update of status on public.ranked_matches
for each row execute function public.kyro_pro_match_result();

-- Compact the ladder when an account is actually deleted.
create or replace function public.kyro_pro_compact() returns trigger
language plpgsql security definer set search_path=public,pg_temp as $$
begin
 perform pg_advisory_xact_lock(17031);
 update public.kyro_pro_ladder l set place=r.n
 from (select player_id,row_number() over(order by place) n from public.kyro_pro_ladder) r
 where l.player_id=r.player_id and l.place<>r.n;
 return old;
end $$;
drop trigger if exists kyro_pro_compact on public.kyro_pro_ladder;
create trigger kyro_pro_compact after delete on public.kyro_pro_ladder
for each row execute function public.kyro_pro_compact();

-- Read a consistent page, with PROs ordered by their real position, not ELO.
create or replace function public.kyro_rank_board(p_pro_only boolean default false,p_offset integer default 0,p_limit integer default 25)
returns jsonb language sql stable security definer set search_path=public,pg_temp as $$
with eligible as (
 select p.id,p.username,p.elo,p.wins,p.losses,l.place as pro_position
 from public.players p left join public.kyro_pro_ladder l on l.player_id=p.id
 where not coalesce(p_pro_only,false) or l.player_id is not null
), page as (
 select * from eligible order by pro_position asc nulls last,elo desc,id
 limit greatest(1,least(coalesce(p_limit,25),100)) offset greatest(0,coalesce(p_offset,0))
)
select jsonb_build_object('total',(select count(*) from eligible),
 'rows',coalesce((select jsonb_agg(to_jsonb(page) order by pro_position asc nulls last,elo desc,id) from page),'[]'::jsonb));
$$;
revoke all on function public.kyro_pro_elo_floor(),public.kyro_pro_enrol(),public.kyro_pro_step(bigint),
 public.kyro_pro_move(uuid,bigint),public.kyro_pro_match_result(),public.kyro_pro_compact(),
 public.kyro_rank_board(boolean,integer,integer) from public,anon,authenticated;
grant execute on function public.kyro_rank_board(boolean,integer,integer) to authenticated;
commit;
notify pgrst,'reload schema';
