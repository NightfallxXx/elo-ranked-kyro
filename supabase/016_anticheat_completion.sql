begin;
revoke execute on function public.kyro_finish_match(uuid,uuid) from public,anon,authenticated;
revoke insert,update,delete,truncate on public.players,public.ranked_matches from public,anon,authenticated;
create table if not exists public.rank_security_events(match_id uuid not null references public.ranked_matches(id) on delete cascade, reporter uuid not null references public.players(id) on delete cascade, reason text not null, created_at timestamptz not null default now(), primary key(match_id,reporter,reason));
alter table public.rank_security_events enable row level security;
revoke all on public.rank_security_events from public,anon,authenticated;
create or replace function public.kyro_rank_security_report(p_match_id uuid,p_reason text) returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or p_reason is null or p_reason not in ('invalid_pose','invalid_result') or not exists(select 1 from public.ranked_matches where id=p_match_id and auth.uid() in (player1,player2)) then raise exception 'Signalement invalide'; end if;
 insert into public.rank_security_events(match_id,reporter,reason) values(p_match_id,auth.uid(),p_reason) on conflict do nothing;
end $$;
revoke all on function public.kyro_rank_security_report(uuid,text) from public,anon;
grant execute on function public.kyro_rank_security_report(uuid,text) to authenticated;
commit;
