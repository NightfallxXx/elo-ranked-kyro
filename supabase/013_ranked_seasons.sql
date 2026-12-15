begin;
create table if not exists public.season_players (
 season date not null, player_id uuid not null references public.players(id) on delete cascade,
 elo integer not null default 500 check(elo>=0), wins integer not null default 0, losses integer not null default 0,
 primary key(season,player_id)
);
alter table public.season_players enable row level security;
revoke all on public.season_players from anon, authenticated;
grant select on public.season_players to authenticated;
drop policy if exists season_read on public.season_players;
create policy season_read on public.season_players for select to authenticated using (true);
create index if not exists season_players_rank on public.season_players(season,elo desc,player_id);
create or replace function public.kyro_season_result() returns trigger
language plpgsql security definer set search_path=public,pg_temp as $$
declare
 month_start date; loser uuid; we integer; le integer; delta integer;
begin
 if new.status is distinct from 'finished' or old.status is not distinct from 'finished' then return new; end if;
 if new.winner is null or new.winner not in (new.player1,new.player2) then return new; end if;
 month_start:=date_trunc('month',coalesce(new.finished_at,now()) at time zone 'UTC')::date;
 loser:=case when new.winner=new.player1 then new.player2 else new.player1 end;
 perform pg_advisory_xact_lock(17013);
 insert into public.season_players(season,player_id) values(month_start,new.winner),(month_start,loser) on conflict do nothing;
 select elo into we from public.season_players where season=month_start and player_id=new.winner;
 select elo into le from public.season_players where season=month_start and player_id=loser;
 delta:=greatest(1,round(32*(1-1/(1+power(10::numeric,(le-we)::numeric/400))))::integer);
 update public.season_players set elo=elo+delta,wins=wins+1 where season=month_start and player_id=new.winner;
 update public.season_players set elo=greatest(0,elo-delta),losses=losses+1 where season=month_start and player_id=loser;
 return new;
end $$;
revoke all on function public.kyro_season_result() from public,anon,authenticated;
drop trigger if exists kyro_season_result on public.ranked_matches;
create trigger kyro_season_result after update of status on public.ranked_matches for each row execute function public.kyro_season_result();
commit;
