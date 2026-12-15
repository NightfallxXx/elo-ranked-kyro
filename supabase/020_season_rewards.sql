begin;
create table if not exists public.season_rewards (
 player_id uuid not null references public.players(id) on delete cascade,
 season date not null, final_elo integer not null check(final_elo>=0),
 tier integer not null check(tier between 0 and 7), claimed_at timestamptz not null default now(),
 primary key(player_id,season)
);
alter table public.season_rewards enable row level security;
revoke all on public.season_rewards from anon,authenticated;
grant select on public.season_rewards to authenticated;
drop policy if exists own_season_rewards on public.season_rewards;
create policy own_season_rewards on public.season_rewards for select to authenticated using(player_id=auth.uid());
create or replace function public.kyro_claim_season_reward(p_season date) returns void
language plpgsql security definer set search_path=public,pg_temp as $$
declare uid uuid:=auth.uid(); e integer;
begin
 if uid is null then raise exception 'Connexion requise'; end if;
 if p_season is null or p_season<>date_trunc('month',p_season::timestamp)::date or p_season>=date_trunc('month',now() at time zone 'UTC')::date then raise exception 'Saison non terminée ou invalide'; end if;
 select elo into e from public.season_players where player_id=uid and season=p_season and wins+losses>=5;
 if not found then raise exception 'Cinq matchs de placement requis'; end if;
 insert into public.season_rewards(player_id,season,final_elo,tier) values(uid,p_season,e,least(7,e/500)) on conflict(player_id,season) do nothing;
end $$;
revoke all on function public.kyro_claim_season_reward(date) from public,anon;
grant execute on function public.kyro_claim_season_reward(date) to authenticated;
commit;
