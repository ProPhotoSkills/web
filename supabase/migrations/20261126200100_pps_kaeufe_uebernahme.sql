-- web_v10 (26.11.2026) – Umbau Konto & Zugang, SCHRITT 3: bisherige Käufe in pps_kaeufe übertragen
-- Erst NACH Schritt 2 (20261126200000_pps_kauf_tabellen.sql) ausführen. Mehrfach ausführbar (keine Doppelten).
-- Liest nur aus user_access und book_access, ändert dort nichts.

-- (28.11.: von Hand eingetragene Bücher ohne Produkt → 'manuell-buecher', siehe 20261128150000)
-- a) Aus book_access: je Bestellung + Produkt eine Zeile (aktiv, solange mindestens ein Buch dieser Bestellung nicht zurückgezogen ist)
insert into public.pps_kaeufe (order_id, produkt_id, kauf_email, kunde_id, status, gekauft_at, zurueck_at, quelle)
select ba.order_id,
       coalesce(ba.product_id, case when ba.granted_via = 'manuell' then 'manuell-buecher' else 'unbekannt' end),
       u.email,
       ba.user_id,
       case when bool_or(ba.revoked_at is null) then 'aktiv' else 'zurueckgezogen' end,
       min(ba.granted_at),
       case when bool_or(ba.revoked_at is null) then null else max(ba.revoked_at) end,
       'uebernahme'
  from public.book_access ba
  left join auth.users u on u.id = ba.user_id
 group by ba.order_id, coalesce(ba.product_id, case when ba.granted_via = 'manuell' then 'manuell-buecher' else 'unbekannt' end), u.email, ba.user_id
on conflict (order_id, produkt_id) do nothing;

-- b) Aus user_access: Digistore-Käufe (Bestellnummer + Produkt)
insert into public.pps_kaeufe (order_id, produkt_id, kauf_email, kunde_id, status, gekauft_at, zurueck_at, quelle)
select ua.digistore_order_id,
       coalesce(ua.digistore_product_id, 'unbekannt'),
       u.email,
       ua.user_id,
       case when ua.has_access then 'aktiv' else 'zurueckgezogen' end,
       coalesce(ua.granted_at, ua.created_at),
       case when ua.has_access then null else ua.revoked_at end,
       'uebernahme'
  from public.user_access ua
  left join auth.users u on u.id = ua.user_id
 where ua.digistore_order_id is not null
on conflict (order_id, produkt_id) do nothing;

-- c) Aus user_access: von Hand freigeschaltet (ohne Bestellnummer, has_access = true) → Produkt 'manuell-mitglied'
insert into public.pps_kaeufe (order_id, produkt_id, kauf_email, kunde_id, status, gekauft_at, quelle)
select 'manuell-' || ua.user_id::text, 'manuell-mitglied', u.email, ua.user_id, 'aktiv',
       coalesce(ua.granted_at, ua.created_at), 'admin'
  from public.user_access ua
  left join auth.users u on u.id = ua.user_id
 where ua.digistore_order_id is null and ua.has_access = true
on conflict (order_id, produkt_id) do nothing;

-- d) Unbekannte Produkte im Katalog sichtbar machen (ohne Rechte – Eric ordnet sie später zu)
insert into public.pps_produkte (produkt_id, name, art, rechte)
select distinct k.produkt_id, 'Unbekanntes Produkt ' || k.produkt_id, 'offen', '{}'::text[]
  from public.pps_kaeufe k
 where not exists (select 1 from public.pps_produkte p where p.produkt_id = k.produkt_id)
on conflict (produkt_id) do nothing;

-- ===================== ZAHLENVERGLEICH (danach einzeln ausführen) =====================
-- Eine Tabelle mit „alt“ und „neu“ nebeneinander:
/*
select 'Konten mit Mitgliederbereich' as was,
       (select count(*) from public.user_access where has_access) as alt,
       (select count(distinct kunde_id) from public.pps_rechte where recht = 'mitglied') as neu
union all
select 'Buch-Rechte (Konto + Buch)',
       (select count(*) from (select distinct user_id, buch from public.book_access where revoked_at is null) x),
       (select count(*) from (
          select distinct r.kunde_id, b.buch
            from public.pps_rechte r
            cross join lateral (select unnest(array['nextlevel','onlocation']) as buch) b
           where r.recht = 'buch:*' or r.recht = 'buch:' || b.buch) y)
union all
select 'Bestellungen gesamt (aktiv)',
       (select count(distinct order_id) from (
          select digistore_order_id as order_id from public.user_access where has_access and digistore_order_id is not null
          union select order_id from public.book_access where revoked_at is null) z),
       (select count(distinct order_id) from public.pps_kaeufe where status = 'aktiv' and quelle <> 'admin');
*/
-- Wer hat ALT den Mitgliederbereich, NEU aber nicht? (erwartet: Konten, die nur ein Buch gekauft haben –
-- alt bekam jeder Käufer den Mitgliederbereich, neu nur MemberAbo/Hand-Freischaltung. Eric entscheidet.)
/*
select u.email, ua.digistore_product_id, ua.granted_via
  from public.user_access ua join auth.users u on u.id = ua.user_id
 where ua.has_access
   and not exists (select 1 from public.pps_rechte r where r.kunde_id = ua.user_id and r.recht = 'mitglied');
*/
