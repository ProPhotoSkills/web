-- web_v11 (28.11.2026) – Umbau Konto & Zugang, SCHRITT 5: Herkunft erfassen (wer, wann, womit)
-- Plan: 1_web/23_lens-(Fotobewertung +Community)/PLAN_umbau-konto-und-zugang_v5.md
-- Ausführen: Supabase „Web Login“ → SQL Editor → New query → einfügen → Run. Mehrfach ausführbar.
-- Erfasst wird NUR: welche App, wann zuerst/zuletzt, Browser oder Android-App, Passwort oder Google.
-- KEIN Standort, KEINE IP-Adresse.

-- 1) Meldung aus einer App nach dem Anmelden (höchstens 1× am Tag je App, steuert die App)
create or replace function public.pps_besuch(p_app text, p_geraet text default 'browser', p_weg text default null)
returns void
language plpgsql
volatile
security definer
set search_path = public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_weg text;
begin
  if v_uid is null then return; end if;
  if p_app not in ('lens','books','web','coach','space','scout') then return; end if;
  if p_geraet not in ('browser','android') then p_geraet := 'browser'; end if;
  -- Anmeldeweg: aus dem Konto (zuverlässiger als von der App), sonst was die App schickt
  select case when coalesce(u.raw_app_meta_data ->> 'provider', '') = 'google' then 'google' else 'passwort' end
    into v_weg from auth.users u where u.id = v_uid;
  v_weg := coalesce(v_weg, case when p_weg in ('passwort','google') then p_weg end);

  insert into public.pps_kunden (kunde_id, herkunft) values (v_uid, p_app)
  on conflict (kunde_id) do nothing;

  insert into public.pps_kunde_app (kunde_id, app, anmeldeweg, geraet)
  values (v_uid, p_app, v_weg, p_geraet)
  on conflict (kunde_id, app) do update
    set zuletzt_at = now(), anmeldeweg = excluded.anmeldeweg, geraet = excluded.geraet;
end
$$;
revoke all on function public.pps_besuch(text, text, text) from public, anon;
grant execute on function public.pps_besuch(text, text, text) to authenticated;

-- 2) Herkunft für alle bisherigen Konten nachtragen (aus dem, was schon da ist)
--    quelle im Konto (Registrierung in Lens/Books) → lens/books · sonst Kauf → kauf · sonst Web-Login → web
insert into public.pps_kunden (kunde_id, herkunft, herkunft_at)
select u.id,
       case
         when u.raw_user_meta_data ->> 'quelle' = 'pps-lens'  then 'lens'
         when u.raw_user_meta_data ->> 'quelle' = 'pps-books' then 'books'
         when exists (select 1 from public.pps_kaeufe k where k.kunde_id = u.id and k.quelle <> 'admin') then 'kauf'
         else 'web'
       end,
       u.created_at
  from auth.users u
on conflict (kunde_id) do nothing;

-- 3) Lens-Nutzung aus den gespeicherten Bewertungen nachtragen (zuerst/zuletzt bewertet)
insert into public.pps_kunde_app (kunde_id, app, zuerst_at, zuletzt_at)
select a.user_id, 'lens', min(a.created_at), max(a.created_at)
  from public.lc_analysen a
 group by a.user_id
on conflict (kunde_id, app) do update
  set zuerst_at  = least(public.pps_kunde_app.zuerst_at, excluded.zuerst_at),
      zuletzt_at = greatest(public.pps_kunde_app.zuletzt_at, excluded.zuletzt_at);

-- Prüfen: select herkunft, count(*) from public.pps_kunden group by herkunft;
--         select * from public.pps_kunden_uebersicht order by konto_seit desc;   (enthält Mails – nur ansehen)
