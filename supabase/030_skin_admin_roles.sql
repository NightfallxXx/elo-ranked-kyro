begin;
-- Full access stays in kyro_admins. Never add skin-only administrators to it.
create table if not exists public.kyro_skin_admins(
  player_id uuid primary key references public.players(id) on delete cascade,
  granted_by uuid references public.players(id) on delete set null,
  granted_at timestamptz not null default now()
);
alter table public.kyro_skin_admins enable row level security;
revoke all on table public.kyro_skin_admins from public,anon,authenticated;

-- Keep the existing admin flag unchanged for the panel, maintenance and custom matches.
create or replace function public.kyro_admin_status() returns jsonb
language sql stable security definer set search_path=public,pg_temp as $$
select jsonb_build_object(
 'admin',exists(select 1 from public.kyro_admins where player_id=auth.uid()),
 'skin_admin',exists(select 1 from public.kyro_skin_admins where player_id=auth.uid()),
 'maintenance',maintenance,'message',message,'announcement',announcement,
 'banned',exists(select 1 from public.kyro_admin_sanctions where player_id=auth.uid() and kind='ban' and until_at>now())
) from public.kyro_admin_config where id=1;
$$;

-- Only the existing full administrators can list or change skin-only administrators.
create or replace function public.kyro_skin_admin_action(op text,args jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare target uuid; query text; changed integer;
begin
 if auth.uid() is null or not exists(select 1 from public.kyro_admins where player_id=auth.uid())
 or exists(select 1 from public.kyro_admin_sanctions where player_id=auth.uid() and kind='ban' and until_at>now()) then
   raise exception 'Accès interdit' using errcode='42501';
 end if;
 if op='list' then
   query:=left(btrim(coalesce(args->>'search','')),80);
   return coalesce((select jsonb_agg(to_jsonb(t) order by t.username,t.id) from (
     select p.id,p.username,
       case when a.player_id is not null then 'owner'
            when s.player_id is not null then 'skin_admin' else 'player' end as role
     from public.players p
     left join public.kyro_admins a on a.player_id=p.id
     left join public.kyro_skin_admins s on s.player_id=p.id
     where (query='' and (a.player_id is not null or s.player_id is not null))
        or (query<>'' and strpos(lower(p.username),lower(query))>0)
     order by p.username,p.id limit 100
   ) t),'[]'::jsonb);
 elsif op in ('grant','revoke') then
   target:=(args->>'id')::uuid;
   if target is null or not exists(select 1 from public.players where id=target) then
     raise exception 'Joueur introuvable';
   end if;
   if exists(select 1 from public.kyro_admins where player_id=target) then
     raise exception 'Administrateur complet protégé';
   end if;
   if op='grant' then
     insert into public.kyro_skin_admins(player_id,granted_by) values(target,auth.uid())
       on conflict(player_id) do nothing;
   else
     delete from public.kyro_skin_admins where player_id=target;
   end if;
   get diagnostics changed = row_count;
   if changed>0 then
     insert into public.kyro_admin_log(actor,action,details)
       values(auth.uid(),'skin_admin_'||op,jsonb_build_object('id',target));
   end if;
   return jsonb_build_object('ok',true,'changed',changed>0);
 else
   raise exception 'Action inconnue';
 end if;
end;$$;
revoke all on function public.kyro_admin_status(),public.kyro_skin_admin_action(text,jsonb) from public,anon,authenticated;
grant execute on function public.kyro_admin_status() to anon,authenticated;
grant execute on function public.kyro_skin_admin_action(text,jsonb) to authenticated;
commit;
notify pgrst,'reload schema';
