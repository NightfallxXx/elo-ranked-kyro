begin;
-- Upgrade the existing admin API without changing its public argument names.
-- Preserve the existing kyro_admin_action(op,args) function contract used by Supabase RPC.
create or replace function public.kyro_admin_action(op text,args jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare target uuid; k text; duration int; result jsonb; new_name text; new_elo int;
begin
if auth.uid() is null or not exists(select 1 from public.kyro_admins where player_id=auth.uid()) then
  raise exception 'Accès interdit';
end if;
if op='dashboard' then
 return jsonb_build_object('players',(select count(*) from public.players),
 'online',(select count(*) from public.kyro_online where seen_at>now()-interval '45 seconds'),
 'matches',(select count(*) from public.ranked_matches where status='waiting'),
 'sanctions',(select count(*) from public.kyro_admin_sanctions where until_at>now()));
elsif op='players' then
 return coalesce((select jsonb_agg(to_jsonb(t)) from
 (select id,username,elo,wins,losses from public.players
 where username ilike '%'||left(coalesce(args->>'search',''),80)||'%'
 order by username limit 100)t),'[]'::jsonb);
elsif op='chat' then
 return coalesce((select jsonb_agg(to_jsonb(t)) from
 (select m.id,p.username,m.body from public.kyro_lobby_messages m
 join public.players p on p.id=m.player_id order by m.id desc limit 50)t),'[]'::jsonb);
elsif op='logs' then
 return coalesce((select jsonb_agg(to_jsonb(t)) from
 (select action,details,created_at from public.kyro_admin_log
 order by id desc limit 50)t),'[]'::jsonb);
elsif op='sanctions' then
 return coalesce((select jsonb_agg(to_jsonb(t)) from
 (select s.*,p.username from public.kyro_admin_sanctions s
 join public.players p on p.id=s.player_id where until_at>now()
 order by until_at limit 100)t),'[]'::jsonb);
elsif op in ('sanction','unsanction','elo','rename') then
 target:=(args->>'id')::uuid;
 if not exists(select 1 from public.players where id=target) then raise exception 'Joueur introuvable'; end if;
 if op in ('sanction','unsanction') then
   k:=args->>'kind';
   if k is null or k not in ('ban','mute') then raise exception 'Type invalide'; end if;
   if exists(select 1 from public.kyro_admins where player_id=target) then raise exception 'Compte protégé'; end if;
   if op='sanction' then
     duration:=(args->>'minutes')::int;
     if duration is null or duration not between 1 and 525600 then raise exception 'Durée invalide'; end if;
     insert into public.kyro_admin_sanctions(player_id,kind,until_at,reason)
     values(target,k,now()+make_interval(mins=>duration),left(coalesce(args->>'reason',''),250))
     on conflict(player_id,kind) do update set until_at=excluded.until_at,reason=excluded.reason;
   else
     delete from public.kyro_admin_sanctions where player_id=target and kind=k;
   end if;
 elsif op='elo' then
   new_elo:=(args->>'elo')::int;
   if new_elo is null or new_elo not between 0 and 100000 then raise exception 'ELO invalide'; end if;
   update public.players set elo=new_elo where id=target;
 elsif op='rename' then
   new_name:=btrim(args->>'name');
   if new_name is null or new_name !~ '^[a-zA-Z0-9_-]{3,20}$' then raise exception 'Pseudo invalide'; end if;
   if exists(select 1 from public.players where lower(username)=lower(new_name) and id<>target) then
     raise exception 'Ce pseudo existe déjà';
   end if;
   update public.players set username=new_name where id=target;
 end if;
elsif op='delete_chat' then
 delete from public.kyro_lobby_messages where id=(args->>'id')::bigint;
elsif op='maintenance' then
 update public.kyro_admin_config set maintenance=(args->>'enabled')::boolean,
 message=left(coalesce(args->>'message',''),500) where id=1;
elsif op='announcement' then
 update public.kyro_admin_config set announcement=left(coalesce(args->>'message',''),500) where id=1;
else raise exception 'Action inconnue';
end if;
insert into public.kyro_admin_log(actor,action,details) values(auth.uid(),op,args);
return jsonb_build_object('ok',true);
end;$$;
revoke all on function public.kyro_admin_action(text,jsonb) from public,anon,authenticated;
grant execute on function public.kyro_admin_action(text,jsonb) to authenticated;
commit;
notify pgrst,'reload schema';
