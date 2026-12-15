begin;
alter table public.season_players add column if not exists placement_complete boolean generated always as (wins + losses >= 5) stored;
create index if not exists season_qualified_rank on public.season_players(season,elo desc,player_id) where placement_complete;
commit;
