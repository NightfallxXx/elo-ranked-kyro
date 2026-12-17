begin;
create table if not exists public.kyro_social_links (
 a uuid not null references public.players(id) on delete cascade,
 b uuid not null references public.players(id) on delete cascade,
 sender uuid not null references public.players(id) on delete cascade,
 accepted boolean not null default false,
 created_at timestamptz not null default now(),
 primary key(a,b), check(a<b), check(sender in(a,b))
);
create table if not exists public.kyro_social_groups (
 id uuid primary key default gen_random_uuid(),
 leader uuid not null references public.players(id) on delete cascade,
 created_at timestamptz not null default now()
);
create table if not exists public.kyro_social_members (
 group_id uuid not null references public.kyro_social_groups(id) on delete cascade,
 player_id uuid primary key references public.players(id) on delete cascade,
 joined_at timestamptz not null default now()
);
create index if not exists kyro_social_members_group_idx on public.kyro_social_members(group_id);
create table if not exists public.kyro_social_invites (
 group_id uuid not null references public.kyro_social_groups(id) on delete cascade,
 recipient uuid not null references public.players(id) on delete cascade,
 created_at timestamptz not null default now(),
 primary key(group_id,recipient)
);
alter table public.kyro_social_links enable row level security;
alter table public.kyro_social_groups enable row level security;
alter table public.kyro_social_members enable row level security;
alter table public.kyro_social_invites enable row level security;
revoke all on public.kyro_social_links,public.kyro_social_groups,public.kyro_social_members,public.kyro_social_invites from public,anon,authenticated;

create or replace function public.kyro_social(p_action text, p_target uuid default null, p_query text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
 me uuid := auth.uid();
 gid uuid; leader_id uuid; q text; other uuid; link_count integer; result jsonb;
begin
 if me is null or not exists(select 1 from public.players where id=me) then raise exception 'Connecte ton compte KYRO.'; end if;
 if p_action not in ('poll','search','request','accept','decline','remove','create_group','invite','accept_group','decline_group','leave_group','kick') then raise exception 'Action invalide.'; end if;
 if p_action='search' then
  q:=left(trim(coalesce(p_query,'')),40);
  if char_length(q)<2 then return '[]'::jsonb; end if;
  select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) into result from (
   select p.id,p.username,p.elo,coalesce(l.accepted,false) as accepted,
    case when l.sender=me and not l.accepted then 'outgoing' when l.sender=p.id and not l.accepted then 'incoming' when l.accepted then 'friend' else 'none' end as relation
   from public.players p left join public.kyro_social_links l on l.a=least(me,p.id) and l.b=greatest(me,p.id)
   where p.id<>me and strpos(lower(p.username),lower(q))>0 order by (lower(p.username)=lower(q)) desc,p.username limit 15
  ) t; return result;
 end if;
 if p_action<>'poll' then
  -- Serialize group and friendship changes, including capacity and membership checks.
  perform pg_catalog.pg_advisory_xact_lock(83007211);
  select m.group_id,g.leader into gid,leader_id from public.kyro_social_members m join public.kyro_social_groups g on g.id=m.group_id where m.player_id=me;
  if p_action in ('request','accept','decline','remove','invite','kick') then
   if p_target is null or p_target=me or not exists(select 1 from public.players where id=p_target) then raise exception 'Joueur invalide.'; end if;
  end if;
  if p_action='request' then
   if (select count(*) from public.kyro_social_links where me in(a,b))>=200 then raise exception 'Liste pleine (200).'; end if;
   if (select count(*) from public.kyro_social_links where sender=me and not accepted)>=25 then raise exception 'Trop de demandes en attente.'; end if;
   if (select count(*) from public.kyro_social_links where p_target in(a,b))>=200 then raise exception 'Liste de ce joueur pleine.'; end if;
   insert into public.kyro_social_links(a,b,sender) values(least(me,p_target),greatest(me,p_target),me) on conflict(a,b) do nothing;
  elsif p_action='accept' then
   update public.kyro_social_links set accepted=true where a=least(me,p_target) and b=greatest(me,p_target) and sender=p_target and not accepted;
   if not found then raise exception 'Demande introuvable.'; end if;
  elsif p_action='decline' then
   delete from public.kyro_social_links where a=least(me,p_target) and b=greatest(me,p_target) and not accepted and sender=p_target;
  elsif p_action='remove' then
   delete from public.kyro_social_links where a=least(me,p_target) and b=greatest(me,p_target);
   delete from public.kyro_social_invites i using public.kyro_social_groups g where i.group_id=g.id and ((g.leader=me and i.recipient=p_target) or (g.leader=p_target and i.recipient=me));
  elsif p_action='create_group' then
   if gid is not null then raise exception 'Tu es déjà dans un groupe.'; end if;
   insert into public.kyro_social_groups(leader) values(me) returning id into gid;
   insert into public.kyro_social_members(group_id,player_id) values(gid,me);
  elsif p_action='invite' then
   if gid is null or leader_id<>me then raise exception 'Seul le chef de groupe peut inviter.'; end if;
   if not exists(select 1 from public.kyro_social_links where a=least(me,p_target) and b=greatest(me,p_target) and accepted) then raise exception 'Invite uniquement tes amis.'; end if;
   if exists(select 1 from public.kyro_social_members where player_id=p_target) then raise exception 'Ce joueur est déjà dans un groupe.'; end if;
   if (select count(*) from public.kyro_social_members where group_id=gid)>=4 then raise exception 'Groupe complet.'; end if;
   delete from public.kyro_social_invites where group_id=gid and created_at<now()-interval '10 minutes';
   if (select count(*) from public.kyro_social_invites where group_id=gid)>=10 then raise exception 'Trop d’invitations en attente.'; end if;
   insert into public.kyro_social_invites(group_id,recipient) values(gid,p_target) on conflict(group_id,recipient) do nothing;
  elsif p_action='accept_group' then
   if gid is not null then raise exception 'Quitte ton groupe avant d’en rejoindre un autre.'; end if;
   if not exists(select 1 from public.kyro_social_invites where group_id=p_target and recipient=me and created_at>now()-interval '10 minutes') then raise exception 'Invitation expirée.'; end if;
   if (select count(*) from public.kyro_social_members where group_id=p_target)>=4 then raise exception 'Groupe complet.'; end if;
   insert into public.kyro_social_members(group_id,player_id) values(p_target,me);
   delete from public.kyro_social_invites where recipient=me;
  elsif p_action='decline_group' then
   delete from public.kyro_social_invites where group_id=p_target and recipient=me;
  elsif p_action='leave_group' then
   if gid is not null then
    delete from public.kyro_social_members where player_id=me;
    if leader_id=me then
     select player_id into other from public.kyro_social_members where group_id=gid order by joined_at,player_id limit 1;
     if other is null then delete from public.kyro_social_groups where id=gid;
     else update public.kyro_social_groups set leader=other where id=gid; delete from public.kyro_social_invites where group_id=gid; end if;
    end if;
   end if;
  elsif p_action='kick' then
   if gid is null or leader_id<>me then raise exception 'Seul le chef peut exclure.'; end if;
   delete from public.kyro_social_members where group_id=gid and player_id=p_target;
  end if;
 end if;
 select m.group_id,g.leader into gid,leader_id from public.kyro_social_members m join public.kyro_social_groups g on g.id=m.group_id where m.player_id=me;
 return jsonb_build_object('me',me,
 'friends',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'username',p.username,'elo',p.elo,'online',coalesce(pr.seen_at>now()-interval '45 seconds',false),'relation',case when l.accepted then 'friend' when l.sender=me then 'outgoing' else 'incoming' end) order by p.username)
 from public.kyro_social_links l join public.players p on p.id=case when l.a=me then l.b else l.a end left join public.kyro_online pr on pr.player_id=p.id where me in(l.a,l.b)),'[]'::jsonb),
 'group',case when gid is null then null else jsonb_build_object('id',gid,'leader',leader_id,'members',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'username',p.username,'online',coalesce(pr.seen_at>now()-interval '45 seconds',false)) order by m.joined_at)
 from public.kyro_social_members m join public.players p on p.id=m.player_id left join public.kyro_online pr on pr.player_id=p.id where m.group_id=gid),'[]'::jsonb)) end,
 'invites',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'username',p.username) order by i.created_at desc) from public.kyro_social_invites i join public.kyro_social_groups g on g.id=i.group_id join public.players p on p.id=g.leader where i.recipient=me and i.created_at>now()-interval '10 minutes'),'[]'::jsonb));
end;
$$;
revoke all on function public.kyro_social(text,uuid,text) from public,anon,authenticated;
grant execute on function public.kyro_social(text,uuid,text) to authenticated;
commit;
