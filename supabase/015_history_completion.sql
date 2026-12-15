begin;
alter table public.ranked_matches add column if not exists score1 integer, add column if not exists score2 integer, add column if not exists elo_delta1 integer, add column if not exists elo_delta2 integer, add column if not exists score_report1 integer[], add column if not exists score_report2 integer[];
create or replace function public.kyro_finish_scored(p_match_id uuid,p_winner uuid,p_score1 integer,p_score2 integer) returns text
language plpgsql security definer set search_path=public,pg_temp as $$
declare m public.ranked_matches%rowtype; uid uuid:=auth.uid(); a integer; b integer; aa integer; bb integer; result text;
begin
 select * into m from public.ranked_matches where id=p_match_id for update;
 if not found or uid is null or uid not in (m.player1,m.player2) then raise exception 'Match inaccessible'; end if;
 if m.status='finished' then return 'finished'; end if;
 if p_score1 is null or p_score2 is null or p_winner is null or not ((p_score1=3 and p_score2 between 0 and 2 and p_winner=m.player1) or (p_score2=3 and p_score1 between 0 and 2 and p_winner=m.player2)) then raise exception 'Score invalide'; end if;
 if uid=m.player1 then update public.ranked_matches set score_report1=array[p_score1,p_score2] where id=m.id returning * into m;
 else update public.ranked_matches set score_report2=array[p_score1,p_score2] where id=m.id returning * into m; end if;
 if m.score_report1 is null or m.score_report2 is null then return 'waiting'; end if;
 if m.score_report1<>m.score_report2 then return 'disputed'; end if;
 perform id from public.players where id in (m.player1,m.player2) order by id for update;
 select elo into a from public.players where id=m.player1;
 select elo into b from public.players where id=m.player2;
 if m.status is distinct from 'waiting' then return m.status; end if;
 if p_winner=m.player1 then aa:=greatest(1,round(32*(1-1/(1+power(10::numeric,(b-a)::numeric/400))))::integer); bb:=-least(b,aa);
 else bb:=greatest(1,round(32*(1-1/(1+power(10::numeric,(a-b)::numeric/400))))::integer); aa:=-least(a,bb); end if;
 update public.players set elo=elo+aa,wins=wins+case when p_winner=m.player1 then 1 else 0 end,losses=losses+case when p_winner=m.player2 then 1 else 0 end where id=m.player1;
 update public.players set elo=elo+bb,wins=wins+case when p_winner=m.player2 then 1 else 0 end,losses=losses+case when p_winner=m.player1 then 1 else 0 end where id=m.player2;
 update public.ranked_matches set status='finished',winner=p_winner,finished_at=now(),score1=p_score1,score2=p_score2,elo_delta1=aa,elo_delta2=bb where id=m.id;
 return 'finished';
end $$;
revoke all on function public.kyro_finish_scored(uuid,uuid,integer,integer) from public,anon;
grant execute on function public.kyro_finish_scored(uuid,uuid,integer,integer) to authenticated;
commit;
