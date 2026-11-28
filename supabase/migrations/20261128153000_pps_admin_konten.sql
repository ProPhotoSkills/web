-- web_v10 (28.11.2026) – Admin-Konten in der neuen Rechte-Welt (vorgezogen aus Schritt 9)
-- Grund (Zahlenvergleich Eric 28.11.): support@prophotoskills.com und prophotoskills@gmail.com hatten ihren
-- Mitgliederbereich nur über die Testkäufe (Produkt 731643, das jetzt keine Rechte mehr gibt). Als Admins
-- sollen sie alles haben. Mehrfach ausführbar. Ändert nichts an user_access/book_access.

insert into public.pps_produkte (produkt_id, name, art, rechte) values
  ('intern-admin', 'Admin (alles)', 'intern', '{admin,mitglied,lens_pro,buch:*,space,scout}')
on conflict (produkt_id) do update set rechte = excluded.rechte, name = excluded.name, art = excluded.art;

insert into public.pps_kaeufe (order_id, produkt_id, kauf_email, kunde_id, status, quelle)
select 'admin-' || u.id::text, 'intern-admin', u.email, u.id, 'aktiv', 'admin'
  from auth.users u
 where lower(u.email) in ('support@prophotoskills.com', 'prophotoskills@gmail.com')
on conflict (order_id, produkt_id) do update set status = 'aktiv', zurueck_at = null, geaendert_at = now();

-- Prüfen: select recht from public.pps_rechte r join auth.users u on u.id = r.kunde_id
--          where u.email = 'support@prophotoskills.com';   → admin, buch:*, lens_pro, mitglied, scout, space
-- Weitere Admins später: Mail in die Liste oben eintragen und nochmal ausführen.
