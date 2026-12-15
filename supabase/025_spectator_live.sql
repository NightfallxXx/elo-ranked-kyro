begin;
create or replace function public.kyro_spectator_publish(p_match uuid,p_frame jsonb) returns void language plpgsql security definer set search_path=public,pg_temp as $$
begin
if auth.uid() is null or not exists(select 1 from public.ranked_matches where id=p_match and auth.uid() in(player1,player2) and status='waiting') then return; end if;
if octet_length(p_frame::text)>4000 then return; end if;
insert into public.kyro_spectator_frames values(p_match,auth.uid(),p_frame,now()) on conflict(match_id,player_id) do update set frame=excluded.frame,seen_at=excluded.seen_at where kyro_spectator_frames.seen_at<now()-interval '200 milliseconds';
end;$$;
commit;