-- ============================================
-- myHQ CabinBook - Supabase Setup
-- Run this entire file in Supabase SQL Editor
-- ============================================

-- 1. PROFILES TABLE (extends Supabase auth.users)
create table public.profiles (
  id uuid references auth.users(id) on delete cascade primary key,
  email text not null,
  full_name text,
  role text not null default 'viewer' check (role in ('admin', 'booker', 'viewer')),
  created_at timestamptz default now()
);

-- 2. CABINS TABLE
create table public.cabins (
  id serial primary key,
  name text not null,
  description text,
  seats integer not null default 4
);

-- Seed cabins
insert into public.cabins (name, description, seats) values
  ('Cabin 1', 'Ground floor meeting room', 6),
  ('Cabin 2', 'Ground floor meeting room', 4),
  ('Cabin 3', 'First floor meeting room', 6),
  ('Cabin 4', 'First floor meeting room', 3);

-- 3. BOOKINGS TABLE
create table public.bookings (
  id uuid default gen_random_uuid() primary key,
  cabin_id integer references public.cabins(id) on delete cascade not null,
  booked_by uuid references public.profiles(id) on delete cascade not null,
  booked_for uuid references public.profiles(id) on delete cascade,  -- for admin booking on behalf
  start_time timestamptz not null,
  end_time timestamptz not null,
  reason text not null,
  status text not null default 'active' check (status in ('active', 'cancelled')),
  cancelled_by uuid references public.profiles(id),
  cancelled_at timestamptz,
  created_at timestamptz default now(),
  -- max 2 hours
  constraint max_two_hours check (end_time - start_time <= interval '2 hours'),
  -- min 1 hour
  constraint min_one_hour check (end_time - start_time >= interval '1 hour'),
  -- end after start
  constraint end_after_start check (end_time > start_time)
);

-- 4. FUNCTION: auto-create profile on signup
create or replace function public.handle_new_user()
returns trigger as $$
begin
  insert into public.profiles (id, email, full_name)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1))
  );
  return new;
end;
$$ language plpgsql security definer;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_user();

-- 5. FUNCTION: check for booking conflicts
create or replace function public.check_booking_conflict(
  p_cabin_id integer,
  p_start_time timestamptz,
  p_end_time timestamptz,
  p_exclude_booking_id uuid default null
)
returns boolean as $$
begin
  return exists (
    select 1 from public.bookings
    where cabin_id = p_cabin_id
      and status = 'active'
      and id is distinct from p_exclude_booking_id
      and tstzrange(start_time, end_time) && tstzrange(p_start_time, p_end_time)
  );
end;
$$ language plpgsql security definer;

-- 6. FUNCTION: office hours validation (9am-7pm Mon-Fri)
create or replace function public.validate_office_hours()
returns trigger as $$
begin
  -- Check Monday-Friday (1=Sunday, 2=Monday ... 6=Friday, 7=Saturday in PostgreSQL DOW is 0=Sun)
  if extract(dow from new.start_time at time zone 'Asia/Kolkata') in (0, 6) then
    raise exception 'Bookings only allowed Monday to Friday';
  end if;
  -- Check 9am-7pm IST
  if extract(hour from new.start_time at time zone 'Asia/Kolkata') < 9 then
    raise exception 'Bookings start no earlier than 9:00 AM';
  end if;
  if extract(hour from new.end_time at time zone 'Asia/Kolkata') > 19 or
     (extract(hour from new.end_time at time zone 'Asia/Kolkata') = 19 and extract(minute from new.end_time at time zone 'Asia/Kolkata') > 0) then
    raise exception 'Bookings must end by 7:00 PM';
  end if;
  return new;
end;
$$ language plpgsql;

create trigger enforce_office_hours
  before insert or update on public.bookings
  for each row execute procedure public.validate_office_hours();

-- 7. ENABLE ROW LEVEL SECURITY
alter table public.profiles enable row level security;
alter table public.cabins enable row level security;
alter table public.bookings enable row level security;

-- 8. RLS POLICIES

-- Profiles: users can read all profiles, update only their own
create policy "Anyone can view profiles"
  on public.profiles for select
  using (auth.role() = 'authenticated');

create policy "Users can update own profile"
  on public.profiles for update
  using (auth.uid() = id);

-- Cabins: anyone authenticated can view
create policy "Anyone can view cabins"
  on public.cabins for select
  using (auth.role() = 'authenticated');

-- Bookings: authenticated users can view all active bookings
create policy "Anyone can view bookings"
  on public.bookings for select
  using (auth.role() = 'authenticated');

-- Bookings: only bookers and admins can insert
create policy "Bookers and admins can create bookings"
  on public.bookings for insert
  with check (
    exists (
      select 1 from public.profiles
      where id = auth.uid() and role in ('booker', 'admin')
    )
  );

-- Bookings: users can cancel their own, admins can cancel any
create policy "Cancel own or admin cancels any"
  on public.bookings for update
  using (
    booked_by = auth.uid()
    or exists (
      select 1 from public.profiles
      where id = auth.uid() and role = 'admin'
    )
  );

-- 9. INDEXES for performance
create index bookings_cabin_time_idx on public.bookings(cabin_id, start_time, end_time);
create index bookings_status_idx on public.bookings(status);
create index bookings_booked_by_idx on public.bookings(booked_by);

-- ============================================
-- MIGRATION (run this instead if cabins/bookings tables already exist):
--
-- alter table public.cabins add column if not exists seats integer not null default 4;
-- update public.cabins set seats = 6 where name = 'Cabin 1';
-- update public.cabins set seats = 4 where name = 'Cabin 2';
-- update public.cabins set seats = 6 where name = 'Cabin 3';
-- update public.cabins set seats = 3 where name = 'Cabin 4';
-- ============================================

-- ============================================
-- AFTER RUNNING THIS FILE:
-- 1. Go to Supabase Auth > Settings
--    - Set email domain restriction to: myhq.in (if available on your plan)
-- 2. To make someone an admin or booker, run:
--    update public.profiles set role = 'admin' where email = 'manager@myhq.in';
--    update public.profiles set role = 'booker' where email = 'employee@myhq.in';
-- 3. Get your project URL and anon key from Supabase > Settings > API
--    and paste them into index.html, app.html, admin.html
-- ============================================
