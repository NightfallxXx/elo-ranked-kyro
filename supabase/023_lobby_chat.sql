begin;
create table if not exists public.kyro_online(player_id uuid primary key references public.players(id) on delete cascade, seen_at timestamptz not null default now());
create table if not exists public.kyro_lobby_messages(id bigint generated always as identity primary key, player_id uuid not null references public.players(id) on delete cascade, body text not null check(char_length(body) between 1 and 250), created_at timestamptz not null default now());
alter table public.kyro_online enable row level security;
alter table public.kyro_lobby_messages enable row level security;
revoke all on public.kyro_online,public.kyro_lobby_messages from public,anon,authenticated;
create or replace function public.kyro_lobby_poll() returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare uid uuid:=auth.uid();
begin
if uid is null or not exists(select 1 from public.players where id=uid) then raise exception 'Profil requis'; end if;
insert into public.kyro_online values(uid,now()) on conflict(player_id) do update set seen_at=excluded.seen_at;
return jsonb_build_object('online',(select count(*) from public.kyro_online where seen_at>now()-interval '45 seconds'),'messages',coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from (select m.id,p.username,m.body,m.created_at from public.kyro_lobby_messages m join public.players p on p.id=m.player_id where m.created_at>now()-interval '24 hours' order by m.id desc limit 50)t),'[]'::jsonb));
end;$$;
create or replace function public.kyro_lobby_send(p_body text) returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare uid uuid:=auth.uid(); b text:=btrim(p_body);
begin
if uid is null or not exists(select 1 from public.players where id=uid) then raise exception 'Profil requis'; end if;
if b is null or char_length(b) not between 1 and 250 then raise exception 'Message invalide'; end if;
perform pg_advisory_xact_lock(hashtextextended(uid::text,223));
if exists(select 1 from public.kyro_lobby_messages where player_id=uid and created_at>now()-interval '3 seconds') then raise exception 'Attends 3 secondes'; end if;
insert into public.kyro_lobby_messages(player_id,body) values(uid,b);
end;$$;
create index if not exists kyro_lobby_sender_time on public.kyro_lobby_messages(player_id,created_at desc);
revoke all on function public.kyro_lobby_poll(),public.kyro_lobby_send(text) from public,anon;
grant execute on function public.kyro_lobby_poll(),public.kyro_lobby_send(text) to authenticated;
commit;