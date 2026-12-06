-- 01_profiles.sql
-- App-facing user data, one row per auth user, created automatically on signup.

-- 1. Table ------------------------------------------------------------------
create table public.profiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 80),
  created_at   timestamptz not null default now()
);

-- 2. Table access (lock 1) ----------------------------------------------------
-- Signed-in users may read profiles and change only their display name.
-- Signed-out users (anon) get nothing.
grant select, update (display_name) on public.profiles to authenticated;

-- 3. Row-level security (lock 2) ----------------------------------------------
-- RLS on = deny everything, then allow only what the policies below say.
alter table public.profiles enable row level security;

create policy "Users can read their own profile"
  on public.profiles for select
  to authenticated
  using ((select auth.uid()) = id);

create policy "Users can update their own profile"
  on public.profiles for update
  to authenticated
  using ((select auth.uid()) = id)
  with check ((select auth.uid()) = id);

-- No insert or delete policy on purpose: only the trigger creates profiles,
-- and deleting the auth user removes the profile (on delete cascade).

-- 4. Signup trigger -----------------------------------------------------------
-- Private schema: not exposed through the Supabase API.
create schema if not exists private;

create function private.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    left(
      coalesce(
        nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''),
        split_part(new.email, '@', 1),
        'New user'
      ),
      80
    )
  );
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function private.handle_new_user();

-- 5. Backfill -----------------------------------------------------------------
-- The trigger only fires for users created from now on. Give every user who
-- signed up before this script ran a profile too. Safe to run more than once.
insert into public.profiles (id, display_name)
select
  u.id,
  left(
    coalesce(
      nullif(trim(u.raw_user_meta_data ->> 'display_name'), ''),
      split_part(u.email, '@', 1),
      'New user'
    ),
    80
  )
from auth.users u
on conflict (id) do nothing;
