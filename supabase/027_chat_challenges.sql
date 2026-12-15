begin;
create table if not exists public.kyro_challenges(id uuid primary key default gen_random_uuid(),sender uuid not null references public.players(id) on delete cascade,recipient uuid not null references public.players(id) on delete cascade,code text not null check(code ~ '^[A-Z2-9]{6}$'),created_at timestamptz not null default now(),status text not null default 'pending' check(status in ('pending','accepted','declined')),check(sender<>recipient));
alter table public.kyro_challenges enable row level security;
revoke all on public.kyro_challenges from anon,authenticated;
grant select on public.kyro_challenges to authenticated;
create policy challenge_read on public.kyro_challenges for select to authenticated using(auth.uid() in(sender,recipient));
create or replace function public.kyro_challenge_send(target uuid,room text) returns void language plpgsql security definer set search_path=public,pg_temp as $$
begin
if auth.uid() is null or target=auth.uid() then raise exception 'Défi invalide'; end if;
perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,27));
if exists(select 1 from public.kyro_challenges where sender=auth.uid() and created_at>now()-interval '30 seconds') then raise exception 'Attends 30 secondes'; end if;
insert into public.kyro_challenges(sender,recipient,code) values(auth.uid(),target,room);
end;$$;
create or replace function public.kyro_challenge_answer(challenge uuid,accept boolean) returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare room text;
begin
update public.kyro_challenges set status=case when accept then 'accepted' else 'declined' end where id=challenge and recipient=auth.uid() and status='pending' and created_at>now()-interval '90 seconds' returning code into room;
if room is null then raise exception 'Défi expiré'; end if;
return case when accept then room else null end;
end;$$;
revoke all on function public.kyro_challenge_send(uuid,text),public.kyro_challenge_answer(uuid,boolean) from public,anon;
grant execute on function public.kyro_challenge_send(uuid,text),public.kyro_challenge_answer(uuid,boolean) to authenticated;
commit;
notify pgrst,'reload schema';