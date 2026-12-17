-- SPARC accounts and remote access.
--
-- People sign in with Apple. Each SPARC box signs in on its own, anonymously, and is linked to one owner
-- with a one-time code the owner's phone hands it over Bluetooth or home Wi-Fi.
--
-- The server only relays: a phone and its box talk on the Realtime channel "box:<boxes.id>", and every
-- message there is the same sealed envelope the phone sends over Wi-Fi (ChaCha20-Poly1305 with the box's
-- pairing key, which never reaches this server). This database holds who owns which box, nothing else:
-- no charging data, no Tesla sign-in, no pairing keys.

-- A box an owner linked. `id` is made here, so nobody can claim a box by guessing its public device id.
create table public.boxes (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users (id) on delete cascade,
  -- The box's own anonymous sign-in. Deleting it unlinks the box.
  box_user_id uuid not null unique references auth.users (id) on delete cascade,
  device_id uuid not null,
  name text not null default 'SPARC' check (char_length(name) between 1 and 30),
  created_at timestamptz not null default now(),
  last_seen timestamptz,
  unique (owner_id, device_id)
);

-- One-time codes an owner's phone gives a nearby box. Only a hash is kept; each code works once, for 10 minutes.
create table public.box_link_codes (
  code_hash text primary key,
  owner_id uuid not null references auth.users (id) on delete cascade,
  expires_at timestamptz not null
);
create index box_link_codes_owner on public.box_link_codes (owner_id);

alter table public.boxes enable row level security;
alter table public.box_link_codes enable row level security;
revoke all on public.boxes from anon, authenticated;
revoke all on public.box_link_codes from anon, authenticated;
grant select (id, owner_id, device_id, name, created_at, last_seen) on public.boxes to authenticated;

-- Owners see their boxes; a box sees itself. Changes go only through the functions below.
create policy "owners and the box itself read" on public.boxes
  for select to authenticated
  using (owner_id = (select auth.uid()) or box_user_id = (select auth.uid()));

-- A real person (signed in with Apple), not a box's anonymous sign-in.
create or replace function public.sparc_is_person() returns boolean
language sql stable set search_path = '' as $$
  select (select auth.uid()) is not null
     and coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
$$;

create or replace function public.sparc_is_box() returns boolean
language sql stable set search_path = '' as $$
  select (select auth.uid()) is not null
     and coalesce(((select auth.jwt()) ->> 'is_anonymous')::boolean, false)
$$;

-- The owner's phone asks for a code, then hands it to the box nearby.
create or replace function public.create_box_link_code() returns text
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  code text := encode(extensions.gen_random_bytes(24), 'hex');
begin
  if not public.sparc_is_person() then
    raise exception 'Sign in with Apple first.' using errcode = '42501';
  end if;
  delete from public.box_link_codes where expires_at < now();
  -- At most five live codes each.
  delete from public.box_link_codes where code_hash in (
    select code_hash from public.box_link_codes where owner_id = me order by expires_at desc offset 4);
  insert into public.box_link_codes (code_hash, owner_id, expires_at)
    values (encode(extensions.digest(code, 'sha256'), 'hex'), me, now() + interval '10 minutes');
  return code;
end $$;

-- The box, signed in anonymously, links itself with the code. Returns the box's id here.
create or replace function public.link_box(code text, device uuid, box_name text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  owner_user uuid;
  previous uuid;
  linked uuid;
  clean text := left(coalesce(nullif(btrim(box_name), ''), 'SPARC'), 30);
begin
  if not public.sparc_is_box() then
    raise exception 'Only a SPARC box links itself.' using errcode = '42501';
  end if;
  if code is null or code !~ '^[0-9a-f]{48}$' then
    raise exception 'That link code is not valid.' using errcode = '22023';
  end if;
  delete from public.box_link_codes c
    where c.code_hash = encode(extensions.digest(code, 'sha256'), 'hex') and c.expires_at > now()
    returning c.owner_id into owner_user;
  if owner_user is null then
    raise exception 'That link code expired. Turn on remote access again.' using errcode = '22023';
  end if;
  -- This sign-in links one box to one owner.
  delete from public.boxes where box_user_id = me and owner_id <> owner_user;
  select box_user_id into previous from public.boxes where owner_id = owner_user and device_id = device;
  insert into public.boxes (owner_id, box_user_id, device_id, name, last_seen)
    values (owner_user, me, device, clean, now())
    on conflict (owner_id, device_id)
    do update set box_user_id = excluded.box_user_id, name = excluded.name, last_seen = now()
    returning id into linked;
  -- The box linked again (say, after a reset): its old sign-in goes.
  if previous is not null and previous <> me then
    delete from auth.users where id = previous and is_anonymous;
  end if;
  return linked;
end $$;

-- The box says it's alive (and its current name). False when its owner removed it.
create or replace function public.box_checkin(box_name text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare found_box boolean;
begin
  if not public.sparc_is_box() then
    raise exception 'Only a SPARC box checks in.' using errcode = '42501';
  end if;
  update public.boxes
    set last_seen = now(), name = left(coalesce(nullif(btrim(box_name), ''), 'SPARC'), 30)
    where box_user_id = auth.uid();
  found_box := found;
  return found_box;
end $$;

-- The box turns remote access off: its sign-in and its row go.
create or replace function public.box_leave() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.sparc_is_box() then
    raise exception 'Only a SPARC box leaves.' using errcode = '42501';
  end if;
  delete from auth.users where id = auth.uid() and is_anonymous;
end $$;

-- An owner removes a box from their account.
create or replace function public.remove_box(box uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.sparc_is_person() then
    raise exception 'Sign in with Apple first.' using errcode = '42501';
  end if;
  delete from auth.users
    where is_anonymous and id in (select box_user_id from public.boxes where id = box and owner_id = auth.uid());
end $$;

-- Deletes the account, every box linked to it and their sign-ins (required for App Store sign-in apps).
create or replace function public.delete_my_account() returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if not public.sparc_is_person() then
    raise exception 'Sign in with Apple first.' using errcode = '42501';
  end if;
  delete from auth.users where is_anonymous and id in (select box_user_id from public.boxes where owner_id = me);
  delete from auth.users where id = me;
end $$;

revoke execute on function public.create_box_link_code() from public, anon;
revoke execute on function public.link_box(text, uuid, text) from public, anon;
revoke execute on function public.box_checkin(text) from public, anon;
revoke execute on function public.box_leave() from public, anon;
revoke execute on function public.remove_box(uuid) from public, anon;
revoke execute on function public.delete_my_account() from public, anon;
grant execute on function public.create_box_link_code() to authenticated;
grant execute on function public.link_box(text, uuid, text) to authenticated;
grant execute on function public.box_checkin(text) to authenticated;
grant execute on function public.box_leave() to authenticated;
grant execute on function public.remove_box(uuid) to authenticated;
grant execute on function public.delete_my_account() to authenticated;

-- The relay: only a box's owner and the box itself may join "box:<id>" and send on it.
-- (RLS is already on for realtime.messages; don't try to enable it here.)
create or replace function public.sparc_relay_allowed(topic text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.boxes b
    where topic = 'box:' || b.id::text
      and (b.owner_id = (select auth.uid()) or b.box_user_id = (select auth.uid()))
  )
$$;
revoke execute on function public.sparc_relay_allowed(text) from public, anon;
grant execute on function public.sparc_relay_allowed(text) to authenticated;

create policy "sparc relay receive" on realtime.messages
  for select to authenticated
  using (realtime.messages.extension = 'broadcast' and public.sparc_relay_allowed((select realtime.topic())));

create policy "sparc relay send" on realtime.messages
  for insert to authenticated
  with check (realtime.messages.extension = 'broadcast' and public.sparc_relay_allowed((select realtime.topic())));
