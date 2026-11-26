-- web_v9 (26.11.2026) – Umbau Konto & Zugang, Schritt 1 (PLAN_umbau-konto-und-zugang_v1.md)
-- Problem: Die Kauf-Meldung (digistore-ipn.ts) suchte bestehende Konten nur unter den ersten 1.000 Konten.
-- Lösung: Konto direkt per E-Mail finden. Nur der Server-Schlüssel (service_role) darf die Funktion aufrufen.
-- Ausführen: Supabase „Web Login“ → SQL Editor → New query → einfügen → Run. Mehrfach ausführbar.

create or replace function public.pps_konto_id_per_mail(p_email text)
returns uuid
language sql
stable
security definer
set search_path = public, auth
as $$
  select u.id
    from auth.users u
   where lower(u.email) = lower(trim(p_email))
   order by u.created_at
   limit 1
$$;

revoke all on function public.pps_konto_id_per_mail(text) from public, anon, authenticated;
grant execute on function public.pps_konto_id_per_mail(text) to service_role;

-- Test (im SQL Editor): select public.pps_konto_id_per_mail('support@prophotoskills.com');  → eine ID
