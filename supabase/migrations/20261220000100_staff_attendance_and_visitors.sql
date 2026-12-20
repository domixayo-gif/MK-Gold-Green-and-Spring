-- MK Gold staff attendance and visitor management.
-- Safe to apply more than once. Existing rows are preserved.

create extension if not exists pgcrypto;

create table if not exists public.staff_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  role text not null default 'employee' check (role in ('admin', 'employee')),
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

alter table public.staff_profiles
  add column if not exists is_active boolean not null default true;
alter table public.staff_profiles
  add column if not exists created_at timestamptz not null default now();

create table if not exists public.staff_attendance (
  id uuid primary key default gen_random_uuid(),
  employee_id uuid not null references public.staff_profiles(id) on delete restrict,
  clock_in timestamptz not null default now(),
  clock_out timestamptz,
  created_at timestamptz not null default now(),
  constraint staff_attendance_clock_order check (clock_out is null or clock_out >= clock_in)
);

create index if not exists staff_attendance_employee_clock_idx
  on public.staff_attendance(employee_id, clock_in desc);
create table if not exists public.visitor_logs (
  id uuid primary key default gen_random_uuid(),
  visitor_name text not null check (length(trim(visitor_name)) between 2 and 120),
  phone text check (phone is null or length(phone) <= 40),
  purpose text not null check (length(trim(purpose)) between 2 and 500),
  host_name text check (host_name is null or length(host_name) <= 120),
  notes text check (notes is null or length(notes) <= 1000),
  check_in_at timestamptz not null default now(),
  check_out_at timestamptz,
  created_by uuid not null references public.staff_profiles(id) on delete restrict,
  checked_out_by uuid references public.staff_profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint visitor_logs_checkout_order check (check_out_at is null or check_out_at >= check_in_at)
);

create index if not exists visitor_logs_check_in_idx
  on public.visitor_logs(check_in_at desc);
create index if not exists visitor_logs_open_idx
  on public.visitor_logs(check_in_at desc) where check_out_at is null;

create or replace function public.is_active_staff()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.staff_profiles p
    where p.id = auth.uid() and p.is_active = true
  );
$$;

create or replace function public.is_staff_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.staff_profiles p
    where p.id = auth.uid() and p.is_active = true and p.role = 'admin'
  );
$$;

alter table public.staff_profiles enable row level security;
alter table public.staff_attendance enable row level security;
alter table public.visitor_logs enable row level security;

-- Replace any older permissive policies on these tables. PostgreSQL combines
-- permissive policies with OR, so leaving an old broad policy would weaken RLS.
do $policies$
declare
  policy_row record;
begin
  for policy_row in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and tablename in ('staff_profiles', 'staff_attendance', 'visitor_logs')
  loop
    execute format('drop policy %I on %I.%I',
      policy_row.policyname, policy_row.schemaname, policy_row.tablename);
  end loop;
end;
$policies$;

drop policy if exists "staff read own profile or admins read all" on public.staff_profiles;
create policy "staff read own profile or admins read all"
on public.staff_profiles for select to authenticated
using (id = auth.uid() or public.is_staff_admin());

drop policy if exists "staff read own attendance or admins read all" on public.staff_attendance;
create policy "staff read own attendance or admins read all"
on public.staff_attendance for select to authenticated
using (employee_id = auth.uid() or public.is_staff_admin());

drop policy if exists "active staff read visitor register" on public.visitor_logs;
create policy "active staff read visitor register"
on public.visitor_logs for select to authenticated
using (public.is_active_staff());

drop policy if exists "active staff add visitor entries" on public.visitor_logs;
create policy "active staff add visitor entries"
on public.visitor_logs for insert to authenticated
with check (public.is_active_staff() and created_by = auth.uid());

-- Attendance mutations are only possible through these authenticated RPCs.
drop policy if exists "staff cannot directly insert attendance" on public.staff_attendance;
drop policy if exists "staff cannot directly update attendance" on public.staff_attendance;
drop policy if exists "staff cannot directly delete attendance" on public.staff_attendance;

create or replace function public.staff_clock_in()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user uuid := auth.uid();
  v_row public.staff_attendance;
begin
  if v_user is null or not exists (
    select 1 from public.staff_profiles
    where id = v_user and is_active = true
  ) then
    return jsonb_build_object('success', false, 'error', 'Active staff account required.');
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user::text, 0));

  select * into v_row from public.staff_attendance
  where employee_id = v_user and clock_out is null
  order by clock_in desc limit 1;

  if found then
    return jsonb_build_object('success', false, 'error', 'You are already clocked in.');
  end if;

  insert into public.staff_attendance(employee_id, clock_in)
  values (v_user, now()) returning * into v_row;

  return jsonb_build_object('success', true, 'attendance_id', v_row.id, 'clock_in', v_row.clock_in);
end;
$$;

create or replace function public.staff_clock_out()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user uuid := auth.uid();
  v_row public.staff_attendance;
begin
  if v_user is null or not exists (
    select 1 from public.staff_profiles
    where id = v_user and is_active = true
  ) then
    return jsonb_build_object('success', false, 'error', 'Active staff account required.');
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user::text, 0));

  update public.staff_attendance
  set clock_out = now()
  where id = (
    select id from public.staff_attendance
    where employee_id = v_user and clock_out is null
    order by clock_in desc limit 1
  )
  returning * into v_row;

  if not found then
    return jsonb_build_object('success', false, 'error', 'No open clock-in was found.');
  end if;

  return jsonb_build_object('success', true, 'attendance_id', v_row.id, 'clock_out', v_row.clock_out);
end;
$$;

create or replace function public.visitor_check_out(p_visitor_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user uuid := auth.uid();
  v_row public.visitor_logs;
begin
  if v_user is null or not exists (
    select 1 from public.staff_profiles
    where id = v_user and is_active = true
  ) then
    return jsonb_build_object('success', false, 'error', 'Active staff account required.');
  end if;

  update public.visitor_logs
  set check_out_at = now(), checked_out_by = v_user
  where id = p_visitor_id and check_out_at is null
  returning * into v_row;

  if not found then
    return jsonb_build_object('success', false, 'error', 'Visitor is already checked out or does not exist.');
  end if;

  return jsonb_build_object('success', true, 'visitor_id', v_row.id, 'check_out_at', v_row.check_out_at);
end;
$$;

create or replace function public.admin_delete_visitor(p_visitor_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $visitor_delete$
begin
  if not public.is_staff_admin() then
    return jsonb_build_object('success', false, 'error', 'Administrator access required.');
  end if;

  delete from public.visitor_logs where id = p_visitor_id;
  if not found then
    return jsonb_build_object('success', false, 'error', 'Visitor record not found.');
  end if;

  return jsonb_build_object('success', true, 'visitor_id', p_visitor_id);
end;
$visitor_delete$;

revoke all on function public.is_active_staff() from public;
revoke all on function public.is_staff_admin() from public;
revoke all on function public.staff_clock_in() from public;
revoke all on function public.staff_clock_out() from public;
revoke all on function public.visitor_check_out(uuid) from public;
revoke all on function public.admin_delete_visitor(uuid) from public;
grant execute on function public.is_active_staff() to authenticated;
grant execute on function public.is_staff_admin() to authenticated;
grant execute on function public.staff_clock_in() to authenticated;
grant execute on function public.staff_clock_out() to authenticated;
grant execute on function public.visitor_check_out(uuid) to authenticated;
grant execute on function public.admin_delete_visitor(uuid) to authenticated;

grant select on public.staff_profiles to authenticated;
grant select on public.staff_attendance to authenticated;
grant select, insert on public.visitor_logs to authenticated;

-- Bootstrap the first administrator manually after the migration:
-- 1. Create/invite the owner's user in Supabase Authentication.
-- 2. In the Supabase SQL Editor, insert a profile for that exact auth user:
--    insert into public.staff_profiles (id, full_name, role, is_active)
--    select id, 'OWNER FULL NAME', 'admin', true from auth.users
--    where lower(email) = lower('OWNER_EMAIL')
--    on conflict (id) do update set role = 'admin', is_active = true;
-- This role promotion is intentionally not exposed through the public website.
