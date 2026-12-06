-- 02_workspaces.sql
-- Workspaces and their members. Every later table (documents, messages,
-- tasks) belongs to a workspace and is protected by private.is_member().

-- 1. Tables -----------------------------------------------------------------
create table public.workspaces(
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 80),
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table public.workspace_members(
  workspace_id uuid references public.workspaces(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  role text not null default 'member' check(role in ('owner', 'member')),
  created_at timestamptz not null default now(),
  primary key (workspace_id, user_id)
);

-- 2. Table access (lock 1) ----------------------------------------------------
-- The app may only send a name. owner_id is filled by its default, auth.uid(),
-- so nobody can create a workspace in someone else's name.
grant select, insert (name), update (name), delete on public.workspaces to authenticated;

-- Read only. Memberships are written by the trigger below (and later by an
-- invite function), never directly by the app.
grant select on public.workspace_members to authenticated;

-- 3. Membership helper --------------------------------------------------------
-- Answers "is the current user a member of this workspace?".
-- security definer: reads workspace_members with the owner's rights, so a
-- policy on workspace_members can call it without recursing into itself.
create function private.is_member(ws uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.workspace_members m
    where m.workspace_id = ws
      and m.user_id = (select auth.uid())
  );
$$;

-- Policies run as the signed-in user, so that role needs to reach the
-- function. The private schema is still not exposed through the API.
grant usage on schema private to authenticated;
revoke execute on function private.is_member(uuid) from public, anon;
grant execute on function private.is_member(uuid) to authenticated;

-- 4. Row-level security (lock 2) ----------------------------------------------
alter table public.workspaces enable row level security;
alter table public.workspace_members enable row level security;

-- The owner check matters right after an insert: the app asks for the new
-- row back before it can rely on the membership row.
create policy "Members can read their workspaces"
  on public.workspaces for select
  to authenticated
  using (owner_id = (select auth.uid()) or private.is_member(id));

create policy "Users can create their own workspaces"
  on public.workspaces for insert
  to authenticated
  with check (owner_id = (select auth.uid()));

create policy "Owners can rename their workspaces"
  on public.workspaces for update
  to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid()));

create policy "Owners can delete their workspaces"
  on public.workspaces for delete
  to authenticated
  using (owner_id = (select auth.uid()));

create policy "Members can see who is in their workspaces"
  on public.workspace_members for select
  to authenticated
  using (private.is_member(workspace_id));

-- 5. Owner membership trigger -------------------------------------------------
-- After a workspace is created, add its creator as the owner member.
create function private.handle_new_workspace()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.workspace_members (workspace_id, user_id, role)
  values (new.id, new.owner_id, 'owner');
  return new;
end;
$$;

create trigger on_workspace_created
  after insert on public.workspaces
  for each row execute function private.handle_new_workspace();
