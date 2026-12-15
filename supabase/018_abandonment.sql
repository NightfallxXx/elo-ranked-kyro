begin;
alter table public.ranked_matches add column if not exists abandoned_by uuid references public.players(id);
create or replace function public.kyro_abandon_match(p_match_id uuid) returns text
language plpgsql security definer set search_path=public,pg_temp as $$
declare m public.ranked_matches%rowtype; uid uuid:=auth.uid(); opponent uuid; we integer; le integer; delta integer;
begin
 if uid is null then raise exception 'Connexion requise'; end if;
 select * into m from public.ranked_matches where id=p_match_id for update;
 if not found or uid not in (m.player1,m.player2) then raise exception 'Match inaccessible'; end if;
 if m.status='finished' then return 'finished'; end if;
 if m.status is distinct from 'waiting' then raise exception 'Match non disponible'; end if;
 opponent:=case when uid=m.player1 then m.player2 else m.player1 end;
 perform id from public.players where id in (uid,opponent) order by id for update;
 select elo into we from public.players where id=opponent;
 select elo into le from public.players where id=uid;
 delta:=greatest(1,round(32*(1-1/(1+power(10::numeric,(le-we)::numeric/400))))::integer);
 update public.players set elo=elo+delta,wins=wins+1 where id=opponent;
 update public.players set elo=greatest(0,elo-delta),losses=losses+1 where id=uid;
 update public.ranked_matches set status='finished',winner=opponent,abandoned_by=uid,finished_at=now() where id=m.id;
 return 'finished';
end $$;
revoke all on function public.kyro_abandon_match(uuid) from public,anon;
grant execute on function public.kyro_abandon_match(uuid) to authenticated;
commit;
