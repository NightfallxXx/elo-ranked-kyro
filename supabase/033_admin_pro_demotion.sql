begin;

-- PRO remains permanent for players and skin-only admins. Only a full panel admin
-- can explicitly demote a full panel admin through the protected ELO action.
create or replace function public.kyro_pro_elo_floor() returns trigger
language plpgsql security definer set search_path=public,pg_temp as $$
begin
 if new.elo>=4000 then new.elo:=4000;
 elsif tg_op='UPDATE' then
  if old.elo<4000 then return new; end if;
  -- The authorized admin action removes the ladder entry before editing ELO.
  -- Normal ranked results leave the entry in place, including for full admins.
  if not (auth.uid() is not null
    and exists(select 1 from public.kyro_admins where player_id=auth.uid())
    and exists(select 1 from public.kyro_admins where player_id=new.id)
    and not exists(select 1 from public.kyro_admin_sanctions where player_id=auth.uid() and kind='ban' and until_at>now())
    and not exists(select 1 from public.kyro_pro_ladder where player_id=new.id)) then
   new.elo:=4000;
  end if;
 end if;
 return new;
end $$;
revoke all on function public.kyro_pro_elo_floor() from public,anon,authenticated;

-- Upgrade the existing admin API without changing its public argument names.
-- Preserve the existing kyro_admin_action(op,args) function contract used by Supabase RPC.
create or replace function public.kyro_admin_action(op text,args jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare target uuid; k text; duration int; result jsonb; new_name text; new_elo int; old_elo int; old_place bigint;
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
 (select p.id,p.username,p.elo,p.wins,p.losses,
  exists(select 1 from public.kyro_admins a where a.player_id=p.id) as is_full_admin
  from public.players p
 where p.username ilike '%'||left(coalesce(args->>'search',''),80)||'%'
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
   select elo into old_elo from public.players where id=target for update;
   if not found then raise exception 'Joueur introuvable'; end if;
   if old_elo>=4000 and new_elo<4000 then
    if not exists(select 1 from public.kyro_admins where player_id=target) then
     raise exception 'PRO permanent : seuls les admins complets peuvent redescendre.' using errcode='42501';
    end if;
    if exists(select 1 from public.kyro_admin_sanctions where player_id=auth.uid() and kind='ban' and until_at>now()) then
     raise exception 'Accès interdit' using errcode='42501';
    end if;
    if exists(select 1 from public.ranked_matches where status='waiting' and target in (player1,player2)) then
     raise exception 'Termine la partie classée avant de modifier le rang PRO.';
    end if;
    -- Serialize with the PRO match/enrol/delete routines. The existing AFTER
    -- DELETE trigger compacts the ladder, all inside this same transaction.
    perform pg_advisory_xact_lock(17031);
    select place into old_place from public.kyro_pro_ladder where player_id=target;
    delete from public.kyro_pro_ladder where player_id=target;
    args:=args||jsonb_build_object('previous_elo',old_elo,'previous_pro_place',old_place,'pro_demoted',true);
   end if;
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
