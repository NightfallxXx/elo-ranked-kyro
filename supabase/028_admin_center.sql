begin;
create table if not exists public.kyro_admins(player_id uuid primary key references public.players(id) on delete cascade);
create table if not exists public.kyro_admin_sanctions(player_id uuid references public.players(id) on delete cascade,kind text check(kind in ('ban','mute')),until_at timestamptz not null,reason text not null,primary key(player_id,kind));
create table if not exists public.kyro_admin_config(id int primary key check(id=1),maintenance boolean not null default false,message text not null default '',announcement text not null default '');
insert into public.kyro_admin_config(id) values(1) on conflict do nothing;
create table if not exists public.kyro_admin_log(id bigint generated always as identity primary key,actor uuid,action text,details jsonb,created_at timestamptz default now());
alter table public.kyro_admins enable row level security;
alter table public.kyro_admin_sanctions enable row level security;
alter table public.kyro_admin_config enable row level security;
alter table public.kyro_admin_log enable row level security;
revoke all on public.kyro_admins,public.kyro_admin_sanctions,public.kyro_admin_config,public.kyro_admin_log from public,anon,authenticated;
create or replace function public.kyro_admin_status() returns jsonb language sql stable security definer set search_path=public,pg_temp as $$
select jsonb_build_object('admin',exists(select 1 from public.kyro_admins where player_id=auth.uid()),'maintenance',maintenance,'message',message,'announcement',announcement,'banned',exists(select 1 from public.kyro_admin_sanctions where player_id=auth.uid() and kind='ban' and until_at>now())) from public.kyro_admin_config where id=1;
$$;
create or replace function public.kyro_admin_action(op text,args jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare target uuid; k text; duration int; result jsonb;
begin
if not exists(select 1 from public.kyro_admins where player_id=auth.uid()) then raise exception 'Accès interdit'; end if;
if op='dashboard' then return jsonb_build_object('players',(select count(*) from public.players),'online',(select count(*) from public.kyro_online where seen_at>now()-interval '45 seconds'),'matches',(select count(*) from public.ranked_matches where status='waiting'),'sanctions',(select count(*) from public.kyro_admin_sanctions where until_at>now())); 
elsif op='players' then return coalesce((select jsonb_agg(to_jsonb(t)) from (select id,username,elo,wins,losses from public.players where username ilike '%'||left(coalesce(args->>'search',''),80)||'%' order by username limit 100)t),'[]'::jsonb);
elsif op='chat' then return coalesce((select jsonb_agg(to_jsonb(t)) from (select m.id,p.username,m.body from public.kyro_lobby_messages m join public.players p on p.id=m.player_id order by m.id desc limit 50)t),'[]'::jsonb);
elsif op='logs' then return coalesce((select jsonb_agg(to_jsonb(t)) from (select action,details,created_at from public.kyro_admin_log order by id desc limit 50)t),'[]'::jsonb);
elsif op='sanctions' then return coalesce((select jsonb_agg(to_jsonb(t)) from (select s.*,p.username from public.kyro_admin_sanctions s join public.players p on p.id=s.player_id where until_at>now() order by until_at limit 100)t),'[]'::jsonb);
elsif op in ('sanction','unsanction','elo','rename') then
target:=(args->>'id')::uuid;
if not exists(select 1 from public.players where id=target) then raise exception 'Joueur introuvable'; end if;
if op in ('sanction','unsanction') then
k:=args->>'kind'; if k not in ('ban','mute') or k is null then raise exception 'Type invalide'; end if;
if exists(select 1 from public.kyro_admins where player_id=target) then raise exception 'Compte protégé'; end if;
if op='sanction' then duration:=(args->>'minutes')::int; if duration is null or duration not between 1 and 525600 then raise exception 'Durée invalide'; end if;
insert into public.kyro_admin_sanctions values(target,k,now()+make_interval(mins=>duration),left(coalesce(args->>'reason',''),250)) on conflict(player_id,kind) do update set until_at=excluded.until_at,reason=excluded.reason;
else delete from public.kyro_admin_sanctions where player_id=target and kind=k; end if;
elsif op='elo' then if (args->>'elo')::int not between 0 and 100000 then raise exception 'ELO invalide'; end if; update public.players set elo=(args->>'elo')::int where id=target;
else if char_length(btrim(args->>'name')) not between 3 and 20 then raise exception 'Pseudo invalide'; end if; update public.players set username=btrim(args->>'name') where id=target; end if;
elsif op='delete_chat' then delete from public.kyro_lobby_messages where id=(args->>'id')::bigint;
elsif op='maintenance' then update public.kyro_admin_config set maintenance=(args->>'enabled')::boolean,message=left(coalesce(args->>'message',''),500) where id=1;
elsif op='announcement' then update public.kyro_admin_config set announcement=left(coalesce(args->>'message',''),500) where id=1;
else raise exception 'Action inconnue'; end if;
insert into public.kyro_admin_log(actor,action,details) values(auth.uid(),op,args);
return jsonb_build_object('ok',true);
end;$$;
create or replace function public.kyro_admin_guard() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin
if exists(select 1 from public.kyro_admin_sanctions where player_id=auth.uid() and until_at>now() and (kind='ban' or (kind='mute' and TG_TABLE_NAME='kyro_lobby_messages'))) then raise exception 'Compte sanctionné'; end if;
if exists(select 1 from public.kyro_admin_config where maintenance) and not exists(select 1 from public.kyro_admins where player_id=auth.uid()) then raise exception 'Maintenance en cours'; end if;
return new;
end;$$;
drop trigger if exists kyro_admin_chat_guard on public.kyro_lobby_messages;
create trigger kyro_admin_chat_guard before insert on public.kyro_lobby_messages for each row execute function public.kyro_admin_guard();
drop trigger if exists kyro_admin_queue_guard on public.matchmaking_queue;
create trigger kyro_admin_queue_guard before insert or update on public.matchmaking_queue for each row execute function public.kyro_admin_guard();
drop trigger if exists kyro_admin_team_guard on public.team_queue;
create trigger kyro_admin_team_guard before insert or update on public.team_queue for each row execute function public.kyro_admin_guard();
drop trigger if exists kyro_admin_challenge_guard on public.kyro_challenges;
create trigger kyro_admin_challenge_guard before insert on public.kyro_challenges for each row execute function public.kyro_admin_guard();
revoke all on function public.kyro_admin_action(text,jsonb),public.kyro_admin_guard(),public.kyro_admin_status() from public,anon,authenticated;
grant execute on function public.kyro_admin_action(text,jsonb) to authenticated;
grant execute on function public.kyro_admin_status() to anon,authenticated;
commit;
notify pgrst,'reload schema';