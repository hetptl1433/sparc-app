-- SPARC accounts, part 2: the owner's profile, the iPhones signed in to the account, and notifications
-- that SPARC Admin sends. Run after 20261214000000_sparc_remote.sql.
--
-- Phones and their owners write only through the functions below. Notifications are written only by
-- SPARC Admin with the project's secret key (service_role), which skips RLS.

-- Profile: what the owner typed when creating the account. The phone number is optional.
create table public.profiles (
  user_id uuid primary key references auth.users (id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 60),
  phone text check (phone ~ '^\+?[0-9][0-9 ().-]{5,22}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.profiles enable row level security;
revoke all on public.profiles from anon, authenticated;
grant select (user_id, name, phone, created_at, updated_at) on public.profiles to authenticated;
create policy "owner reads profile" on public.profiles for select to authenticated
  using (user_id = (select auth.uid()));

-- Each iPhone signed in to an account: how many devices it has, where to send alerts, and which SPARC boxes
-- that iPhone is paired with (so SPARC Admin can reach the owner of a box even before remote access is on).
create table public.phones (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  installation uuid not null,
  name text not null check (char_length(name) between 1 and 60),
  app_version text check (char_length(app_version) <= 24),
  push_token text check (push_token ~ '^[0-9a-f]{64,200}$'),
  push_sandbox boolean not null default false,
  box_devices uuid[] not null default '{}' check (cardinality(box_devices) <= 10),
  created_at timestamptz not null default now(),
  last_seen timestamptz not null default now(),
  unique (user_id, installation)
);
create index phones_box_devices on public.phones using gin (box_devices);
alter table public.phones enable row level security;
revoke all on public.phones from anon, authenticated;
grant select (id, installation, name, app_version, created_at, last_seen) on public.phones to authenticated;
create policy "owner reads phones" on public.phones for select to authenticated
  using (user_id = (select auth.uid()));

-- Messages for the owner, shown on Home and sent as a notification when the iPhone allows it.
create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  box_device uuid,
  title text not null check (char_length(title) between 1 and 80),
  body text check (char_length(body) <= 400),
  level text not null default 'info' check (level in ('info', 'warning')),
  source text not null default 'admin' check (source in ('admin', 'auto')),
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index notifications_user on public.notifications (user_id, created_at desc);
alter table public.notifications enable row level security;
revoke all on public.notifications from anon, authenticated;
grant select (id, box_device, title, body, level, created_at, read_at) on public.notifications to authenticated;
create policy "owner reads notifications" on public.notifications for select to authenticated
  using (user_id = (select auth.uid()));

create or replace function public.save_profile(full_name text, phone_number text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  clean_phone text := nullif(btrim(coalesce(phone_number, '')), '');
begin
  if not public.sparc_is_person() then
    raise exception 'Sign in with Apple first.' using errcode = '42501';
  end if;
  insert into public.profiles (user_id, name, phone)
  values (me, btrim(full_name), clean_phone)
  on conflict (user_id) do update set name = excluded.name, phone = excluded.phone, updated_at = now();
end $$;

-- Called on sign-in and whenever the iPhone's alert token or paired boxes change.
create or replace function public.register_phone(install uuid, phone_name text, version text, token text,
                                                 sandbox boolean, boxes uuid[]) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if not public.sparc_is_person() then
    raise exception 'Sign in with Apple first.' using errcode = '42501';
  end if;
  -- An alert token belongs to one iPhone and one account: the last account to sign in on it gets the alerts.
  if token is not null then
    update public.phones set push_token = null where push_token = token and not (user_id = me and installation = install);
  end if;
  insert into public.phones (user_id, installation, name, app_version, push_token, push_sandbox, box_devices)
  values (me, install, coalesce(nullif(btrim(phone_name), ''), 'iPhone'), version, token, coalesce(sandbox, false),
          coalesce(boxes[1:10], '{}'))
  on conflict (user_id, installation) do update
    set name = excluded.name, app_version = excluded.app_version, push_token = excluded.push_token,
        push_sandbox = excluded.push_sandbox, box_devices = excluded.box_devices, last_seen = now();
  -- Keep the list short: an account rarely has more than a few iPhones.
  delete from public.phones where user_id = me and id not in (
    select id from public.phones where user_id = me order by last_seen desc limit 20);
end $$;

-- Sign-out: this iPhone stops getting the account's alerts.
create or replace function public.forget_phone(install uuid) returns void
language sql security definer set search_path = '' as $$
  delete from public.phones where user_id = (select auth.uid()) and installation = install
$$;

create or replace function public.dismiss_notification(note uuid) returns void
language sql security definer set search_path = '' as $$
  update public.notifications set read_at = now()
  where id = note and user_id = (select auth.uid()) and read_at is null
$$;

revoke execute on function public.save_profile(text, text) from public, anon;
revoke execute on function public.register_phone(uuid, text, text, text, boolean, uuid[]) from public, anon;
revoke execute on function public.forget_phone(uuid) from public, anon;
revoke execute on function public.dismiss_notification(uuid) from public, anon;
grant execute on function public.save_profile(text, text) to authenticated;
grant execute on function public.register_phone(uuid, text, text, text, boolean, uuid[]) to authenticated;
grant execute on function public.forget_phone(uuid) to authenticated;
grant execute on function public.dismiss_notification(uuid) to authenticated;

-- SPARC Admin only (secret key): every account with its profile, boxes and iPhones.
create or replace function public.admin_accounts() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(a order by a ->> 'createdAt' desc), '[]'::jsonb) from (
    select jsonb_build_object(
      'id', u.id, 'email', u.email, 'createdAt', u.created_at, 'lastSignInAt', u.last_sign_in_at,
      'name', p.name, 'phone', p.phone,
      'boxes', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'deviceId', b.device_id, 'name', b.name,
                                                             'lastSeen', b.last_seen) order by b.created_at)
                         from public.boxes b where b.owner_id = u.id), '[]'::jsonb),
      'phones', coalesce((select jsonb_agg(jsonb_build_object('name', f.name, 'appVersion', f.app_version,
                                                              'lastSeen', f.last_seen, 'alerts', f.push_token is not null,
                                                              'boxDevices', f.box_devices) order by f.last_seen desc)
                          from public.phones f where f.user_id = u.id), '[]'::jsonb),
      'unread', (select count(*) from public.notifications n where n.user_id = u.id and n.read_at is null)
    ) as a
    from auth.users u
    left join public.profiles p on p.user_id = u.id
    where not coalesce(u.is_anonymous, false)
  ) accounts
$$;
revoke execute on function public.admin_accounts() from public, anon, authenticated;
grant execute on function public.admin_accounts() to service_role;
