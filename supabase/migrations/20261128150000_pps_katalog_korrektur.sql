-- web_v10 (28.11.2026) – Katalog-Korrektur nach Schritt 3 (Eric 28.11.: zwei „Unbekanntes Produkt“-Zeilen)
-- Ausführen NACH 20261126200000 + 20261126200100. Mehrfach ausführbar.
--
-- 731643 = Digistore-Testkauf-Produkt vom 24.09.2026 (2 Testkäufe beim Einrichten der Digistore-Anbindung,
--          siehe 1_web/03_web-(login)/STATUS_v14: „bisher nur mit dem Testkauf-Produkt getestet“) → keine Rechte.
-- 'unbekannt' = von Hand eingetragene Bücher für das Google-Play-Prüfkonto (Bestellung „google-play-review“,
--          PPS Books) → eigenes internes Produkt mit beiden Büchern, damit der Prüfer sie nach Schritt 7 behält.

update public.pps_produkte
   set name = 'Digistore-Testkauf-Produkt (Sept. 2026)', art = 'intern', rechte = '{}'
 where produkt_id = '731643';

insert into public.pps_produkte (produkt_id, name, art, rechte) values
  ('manuell-buecher', 'Bücher (von Hand, z. B. Google-Play-Prüfkonto)', 'intern', '{buch:nextlevel,buch:onlocation}')
on conflict (produkt_id) do update set name = excluded.name, art = excluded.art, rechte = excluded.rechte;

-- v2 (28.11.): auch wenn Schritt 3 danach noch einmal lief → erst die richtige Zeile sicherstellen, dann die „unbekannt“-Zeile löschen
insert into public.pps_kaeufe (order_id, produkt_id, kauf_email, kunde_id, status, gekauft_at, quelle)
select order_id, 'manuell-buecher', kauf_email, kunde_id, status, gekauft_at, 'admin'
  from public.pps_kaeufe
 where produkt_id = 'unbekannt' and order_id = 'google-play-review'
on conflict (order_id, produkt_id) do nothing;

delete from public.pps_kaeufe
 where produkt_id = 'unbekannt' and order_id = 'google-play-review';

update public.pps_kaeufe set quelle = 'admin', geaendert_at = now()
 where produkt_id = 'manuell-buecher' and quelle <> 'admin';

delete from public.pps_produkte p
 where p.produkt_id = 'unbekannt'
   and not exists (select 1 from public.pps_kaeufe k where k.produkt_id = 'unbekannt');

-- Prüfen: select produkt_id, name, art, rechte from public.pps_produkte order by produkt_id;  → 8 Zeilen, ohne „unbekannt“, mit „manuell-buecher“
