-- PPS Books – Freischaltung je Buch (web_v8, Claude 14.11.2026) – ersetzt 20261114120000 (web_v7)
-- v8: läuft auch, wenn es public.has_role / user_roles in der Datenbank nicht gibt
--     (Eric 14.11.: Fehler „function public.has_role(uuid, unknown) does not exist“).
--     Admin = Konto support@prophotoskills.com (direkt über die E-Mail), Übernahme alter Käufer nur,
--     wenn user_access mit den Digistore-Spalten da ist.
-- Einmal im Supabase-Projekt „Web Login“ (rkgjuq…) ausführen: SQL Editor → einfügen → Run.
-- Darf mehrfach laufen. Ändert nichts an user_access (Zugang content).
--
-- Zuordnung Kauf → Bücher (Eric 14.11.: „so machen wir das“):
--   Beginner             = mit kostenlosem Konto (regelt das Tor books-gate, nicht diese Tabelle)
--   612113 Next Level    → nextlevel
--   652061 On Location   → onlocation
--   629796 MemberAbo     → nextlevel + onlocation

-- 1) Welche Digistore-Produkte schalten welche Bücher frei
create table if not exists public.book_products (
  product_id text primary key,
  name       text not null,
  buecher    text[] not null,
  created_at timestamptz not null default now()
);

insert into public.book_products (product_id, name, buecher) values
  ('612113', 'Photoguide Next Level',  array['nextlevel']),
  ('652061', 'Photoguide On Location', array['onlocation']),
  ('629796', 'MemberAbo',              array['nextlevel','onlocation'])
on conflict (product_id) do update set name = excluded.name, buecher = excluded.buecher;

alter table public.book_products enable row level security;
grant select on public.book_products to authenticated;
grant all on public.book_products to service_role;
drop policy if exists "Alle Angemeldeten lesen Produkt-Zuordnung" on public.book_products;
create policy "Alle Angemeldeten lesen Produkt-Zuordnung" on public.book_products
  for select to authenticated using (true);

-- 2) Buch-Rechte: eine Zeile je Nutzer + Buch + Bestellung
create table if not exists public.book_access (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  buch        text not null,
  order_id    text not null,
  product_id  text,
  granted_via text not null default 'digistore_ipn',
  granted_at  timestamptz not null default now(),
  revoked_at  timestamptz,
  unique (user_id, buch, order_id)
);
create index if not exists book_access_order_idx on public.book_access (order_id);

alter table public.book_access enable row level security;
grant select on public.book_access to authenticated;
grant all on public.book_access to service_role;
drop policy if exists "Nutzer lesen eigene Buch-Rechte" on public.book_access;
create policy "Nutzer lesen eigene Buch-Rechte" on public.book_access
  for select to authenticated using (user_id = auth.uid());
drop policy if exists "Admins lesen alle Buch-Rechte" on public.book_access; -- aus web_v7, nicht mehr nötig

-- 3) Was darf der angemeldete Nutzer lesen? (fragt das Tor books-gate mit dem Token des Nutzers)
--    Admin (support@prophotoskills.com) → '*' = alle Bücher
create or replace function public.meine_buecher()
returns text[]
language sql
stable
security definer
set search_path = public
as $$
  select case
    when auth.uid() is null then array[]::text[]
    when exists (select 1 from auth.users u
                  where u.id = auth.uid() and lower(u.email) = 'support@prophotoskills.com') then array['*']
    else coalesce(
      (select array_agg(distinct buch order by buch)
         from public.book_access
        where user_id = auth.uid() and revoked_at is null),
      array[]::text[])
  end
$$;
revoke all on function public.meine_buecher() from public, anon;
grant execute on function public.meine_buecher() to authenticated;

-- 4) Bestehende Käufer übernehmen – nur wenn user_access mit den Digistore-Spalten existiert
do $$
begin
  if (select count(*) from information_schema.columns
       where table_schema = 'public' and table_name = 'user_access'
         and column_name in ('user_id','has_access','digistore_order_id','digistore_product_id','granted_at')) = 5 then
    insert into public.book_access (user_id, buch, order_id, product_id, granted_via, granted_at)
    select ua.user_id, b.buch, coalesce(ua.digistore_order_id, 'alt-' || ua.user_id::text), ua.digistore_product_id,
           'uebernahme_user_access', coalesce(ua.granted_at, now())
      from public.user_access ua
      join public.book_products bp on bp.product_id = ua.digistore_product_id
      cross join lateral unnest(bp.buecher) as b(buch)
     where ua.has_access = true
    on conflict (user_id, buch, order_id) do nothing;
  end if;
end $$;
