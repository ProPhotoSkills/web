-- web_v10 (26.11.2026) – Umbau Konto & Zugang, SCHRITT 2: neue Tabellen anlegen (leer) + Produkt-Katalog
-- Plan: 1_web/23_lens-(Fotobewertung +Community)/PLAN_umbau-konto-und-zugang_v3.md · Konzept: KONZEPT_konto-und-zugang_v4.md
-- Ausführen: Supabase „Web Login“ → SQL Editor → New query → einfügen → Run. Mehrfach ausführbar.
-- Ändert NICHTS an den bisherigen Tabellen (user_access, book_access, book_products, lc_…). Keine App liest diese Tabellen schon.
-- Zurück: siehe ganz unten (auskommentiert).

-- 1) Produkt-Katalog: Digistore-Produkt → Rechte
create table if not exists public.pps_produkte (
  produkt_id text primary key,                 -- Digistore-Produkt-ID (oder intern, z. B. 'manuell-mitglied')
  name       text not null,
  art        text not null default 'offen' check (art in ('abo','einmal','intern','offen')),
  rechte     text[] not null default '{}',     -- z. B. {mitglied,lens_pro,buch:*,space,scout}
  created_at timestamptz not null default now()
);

insert into public.pps_produkte (produkt_id, name, art, rechte) values
  ('629796',           'MemberAbo (= Member)',            'abo',    '{mitglied,lens_pro,buch:*,space,scout}'),
  ('612113',           'Photoguide Next Level',           'einmal', '{buch:nextlevel}'),
  ('652061',           'Photoguide On Location',          'einmal', '{buch:onlocation}'),
  ('manuell-mitglied', 'Mitgliederbereich (von Hand)',    'intern', '{mitglied}'),
  ('manuell-buecher',  'Bücher (von Hand, z. B. Google-Play-Prüfkonto)', 'intern', '{buch:nextlevel,buch:onlocation}'),
  ('NEU-space',        'Space (Community) – Platzhalter', 'offen',  '{space}'),
  ('NEU-scout',        'Scout (Fotoplätze-App) – Platzhalter', 'offen', '{scout}')
on conflict (produkt_id) do nothing;   -- spätere Änderungen von Hand bleiben erhalten

-- 2) Käufe: eine Zeile je Bestellung und Produkt (der „Key“)
create table if not exists public.pps_kaeufe (
  order_id    text not null,                   -- Digistore-Bestellnummer
  produkt_id  text not null,                   -- bewusst ohne Fremdschlüssel: unbekannte Produkte gehen nicht verloren
  kauf_email  text,
  kunde_id    uuid references auth.users(id) on delete set null,   -- Konto gelöscht → Kauf bleibt als Nachweis
  status      text not null default 'aktiv' check (status in ('aktiv','zurueckgezogen')),
  gekauft_at  timestamptz not null default now(),
  zurueck_at  timestamptz,
  quelle      text not null default 'digistore_ipn' check (quelle in ('digistore_ipn','uebernahme','admin')),
  geaendert_at timestamptz not null default now(),
  primary key (order_id, produkt_id)
);
create index if not exists pps_kaeufe_kunde_idx on public.pps_kaeufe (kunde_id);
create index if not exists pps_kaeufe_mail_idx  on public.pps_kaeufe (lower(kauf_email));

-- 3) Herkunft je Kunde (Schritt 5 befüllt sie)
create table if not exists public.pps_kunden (
  kunde_id    uuid primary key references auth.users(id) on delete cascade,
  herkunft    text not null check (herkunft in ('lens','books','web','coach-uebernahme','kauf','space','scout','unbekannt')),
  herkunft_at timestamptz not null default now()
);

-- 4) Nutzung je Kunde und App (Schritt 5 befüllt sie)
create table if not exists public.pps_kunde_app (
  kunde_id   uuid not null references auth.users(id) on delete cascade,
  app        text not null check (app in ('lens','books','web','coach','space','scout')),
  zuerst_at  timestamptz not null default now(),
  zuletzt_at timestamptz not null default now(),
  anmeldeweg text check (anmeldeweg in ('passwort','google')),
  geraet     text check (geraet in ('browser','android')),
  primary key (kunde_id, app)
);

-- 5) Sicherheit: RLS an; Nutzer sehen nur ihre eigenen Zeilen, schreiben nie direkt
alter table public.pps_produkte  enable row level security;
alter table public.pps_kaeufe    enable row level security;
alter table public.pps_kunden    enable row level security;
alter table public.pps_kunde_app enable row level security;

revoke all on public.pps_produkte, public.pps_kaeufe, public.pps_kunden, public.pps_kunde_app from anon, authenticated;
grant select on public.pps_produkte, public.pps_kaeufe, public.pps_kunden, public.pps_kunde_app to authenticated;
grant all    on public.pps_produkte, public.pps_kaeufe, public.pps_kunden, public.pps_kunde_app to service_role;

drop policy if exists "Angemeldete lesen Katalog" on public.pps_produkte;
create policy "Angemeldete lesen Katalog" on public.pps_produkte for select to authenticated using (true);
drop policy if exists "Nutzer lesen eigene Käufe" on public.pps_kaeufe;
create policy "Nutzer lesen eigene Käufe" on public.pps_kaeufe for select to authenticated using (kunde_id = auth.uid());
drop policy if exists "Nutzer lesen eigene Herkunft" on public.pps_kunden;
create policy "Nutzer lesen eigene Herkunft" on public.pps_kunden for select to authenticated using (kunde_id = auth.uid());
drop policy if exists "Nutzer lesen eigene Nutzung" on public.pps_kunde_app;
create policy "Nutzer lesen eigene Nutzung" on public.pps_kunde_app for select to authenticated using (kunde_id = auth.uid());

-- 6) Rechte je Kunde (berechnet). Nur Server/Admin; Apps fragen später über eine Funktion (Schritt 6–8).
create or replace view public.pps_rechte as
  select distinct k.kunde_id, unnest(p.rechte) as recht
    from public.pps_kaeufe k
    join public.pps_produkte p on p.produkt_id = k.produkt_id
   where k.status = 'aktiv' and k.kunde_id is not null;
revoke all on public.pps_rechte from anon, authenticated;
grant select on public.pps_rechte to service_role;

-- 7) Kunden-Übersicht wie Erics Spalten – nur im SQL Editor / Server (enthält E-Mails)
create or replace view public.pps_kunden_uebersicht as
  select u.email,
         u.created_at::date as konto_seit,
         ku.herkunft,
         max(case when a.app = 'lens'  then a.zuletzt_at end)::date as lens_zuletzt,
         max(case when a.app = 'books' then a.zuletzt_at end)::date as books_zuletzt,
         max(case when a.app = 'web'   then a.zuletzt_at end)::date as web_zuletzt,
         max(case when a.app = 'coach' then a.zuletzt_at end)::date as coach_zuletzt,
         max(case when a.app = 'space' then a.zuletzt_at end)::date as space_zuletzt,
         max(case when a.app = 'scout' then a.zuletzt_at end)::date as scout_zuletzt,
         (select string_agg(distinct p.name, ', ')
            from public.pps_kaeufe k join public.pps_produkte p on p.produkt_id = k.produkt_id
           where k.kunde_id = u.id and k.status = 'aktiv') as aktive_kaeufe
    from auth.users u
    left join public.pps_kunden ku on ku.kunde_id = u.id
    left join public.pps_kunde_app a on a.kunde_id = u.id
   group by u.id, u.email, u.created_at, ku.herkunft;
revoke all on public.pps_kunden_uebersicht from anon, authenticated;
grant select on public.pps_kunden_uebersicht to service_role;

-- Prüfen: select * from public.pps_produkte;   → 7 Zeilen

-- ZURÜCK (nur falls nötig, dann diese Zeilen ohne „--“ ausführen):
-- drop view if exists public.pps_kunden_uebersicht; drop view if exists public.pps_rechte;
-- drop table if exists public.pps_kunde_app, public.pps_kunden, public.pps_kaeufe, public.pps_produkte;
