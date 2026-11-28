// Digistore24 IPN-Webhook (v6 — schreibt zusätzlich in die neue Kauf-Liste pps_kaeufe)
// Ablage: src/routes/api/digistore-ipn.ts
//
// v6 (web_v10, 26.11.2026, Umbau Konto & Zugang Schritt 4): Jeder Kauf/jede Rückgabe wird ZUSÄTZLICH in
//   public.pps_kaeufe geschrieben (eine Zeile je Bestellung + Produkt). Die alten Tabellen user_access und
//   book_access laufen unverändert weiter. Fehler beim Schreiben in pps_kaeufe werden nur protokolliert
//   und brechen die bisherige Freischaltung NIE ab. Unbekannte Produkte landen automatisch im Katalog
//   pps_produkte (ohne Rechte). Tabellen: supabase/migrations/20261126200000_pps_kauf_tabellen.sql
//
// v5 (web_v9, 26.11.2026): Bestehendes Konto wird direkt per E-Mail gefunden
//   (SQL-Funktion pps_konto_id_per_mail, supabase/migrations/20261126190000_konto_per_mail.sql)
//   statt in der Liste der ersten 1.000 Konten (listUsers perPage 1000 – ab Konto 1.001 wäre ein
//   bestehender Käufer nicht gefunden worden). Sonst unverändert.
//
// v4 (web_v7, 14.11.2026): Nur ERGÄNZT – user_access (Zugang content) läuft unverändert.
//   Neu: Kauf → Zeilen in book_access je Buch laut Tabelle book_products
//        (612113 Next Level → nextlevel · 652061 On Location → onlocation ·
//         629796 MemberAbo → nextlevel + onlocation). Beginner ist frei (regelt books-gate).
//   Neu: Rückgabe/Erstattung/Rückbuchung → revoked_at in book_access für diese Bestellung.
//   Tabellen: supabase/migrations/20261114140000_books_freischaltung.sql
//
// Ereignisse, die aktiv behandelt werden:
//   on_payment        → Account anlegen/finden, has_access = true
//   last_paid_day     → has_access = false (Digistore24s offizielle Empfehlung
//                        für sowohl Kündigung als auch Rückgabe — der Kunde
//                        behält Zugriff bis zum Ende der bezahlten Periode,
//                        erst DANN kommt dieses Ereignis)
//   on_refund         → has_access = false (zusätzliche Absicherung)
//   on_chargeback     → has_access = false (sofort, keine Kulanzfrist)
//
// Bewusst NICHT behandelt (laut Digistore24-Doku falsch für Zugriffssperren):
//   on_payment_missed → nur ein Zahlungsversuch schlägt fehl, kein Endzustand
//   on_rebill_cancelled → Kunde hat gekündigt, behält aber Zugriff bis
//                          last_paid_day
//   alle anderen Events → werden geloggt, sonst ignoriert, Antwort "OK"
//
// Benötigte Secrets (Cloudflare Runtime-Variablen bei web):
//   DIGISTORE_SHA_PASSPHRASE   — das "IPN-Kennwort" aus der Digistore24-Anbindung
//   SUPABASE_URL
//   SUPABASE_SERVICE_ROLE_KEY

import { createFileRoute } from "@tanstack/react-router";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";

const ACTIVATION_REDIRECT_URL = "https://web.prophotoskills.workers.dev/activate";

const GRANT_EVENTS = new Set(["on_payment"]);

/** Alle Produkt-IDs einer Meldung (product_id und – falls Digistore sie schickt – product_id_1, _2 …). */
function produktIds(params: Record<string, string>): string[] {
  const ids = Object.entries(params)
    .filter(([k, v]) => /^product_id(_\d+)?$/.test(k) && v)
    .map(([, v]) => String(v).trim());
  return [...new Set(ids)];
}

/** v6: Kauf in die neue Kauf-Liste pps_kaeufe schreiben (wiederholbar). Gibt Fehlertext oder null zurück. */
async function kaufListeEintragen(
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  supabaseAdmin: SupabaseClient<any, any, any>,
  userId: string,
  orderId: string,
  email: string | null,
  params: Record<string, string>,
): Promise<string | null> {
  const ids = produktIds(params);
  if (ids.length === 0) ids.push("unbekannt");
  // Unbekannte Produkte im Katalog sichtbar machen (ohne Rechte; bestehende Einträge bleiben unberührt)
  const { error: katalogFehler } = await supabaseAdmin.from("pps_produkte").upsert(
    ids.map((id) => ({ produkt_id: id, name: params["product_name"] ? String(params["product_name"]).slice(0, 120) : `Produkt ${id}`, art: "offen", rechte: [] })),
    { onConflict: "produkt_id", ignoreDuplicates: true },
  );
  if (katalogFehler) return katalogFehler.message;
  const jetzt = new Date().toISOString();
  const { error } = await supabaseAdmin.from("pps_kaeufe").upsert(
    ids.map((id) => ({
      order_id: orderId,
      produkt_id: id,
      kauf_email: email,
      kunde_id: userId,
      status: "aktiv",
      zurueck_at: null,
      quelle: "digistore_ipn",
      geaendert_at: jetzt,
    })),
    { onConflict: "order_id,produkt_id" },
  );
  return error ? error.message : null;
}

/** Buch-Rechte für eine Bestellung eintragen (wiederholbar: doppelte Zeilen werden übersprungen). */
async function buchRechteEintragen(
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  supabaseAdmin: SupabaseClient<any, any, any>,
  userId: string,
  orderId: string,
  params: Record<string, string>,
): Promise<string | null> {
  const ids = produktIds(params);
  if (ids.length === 0) return null;
  const { data: produkte, error } = await supabaseAdmin
    .from("book_products")
    .select("product_id, buecher")
    .in("product_id", ids);
  if (error) return error.message;
  const zeilen = (produkte ?? []).flatMap((p: { product_id: string; buecher: string[] }) =>
    p.buecher.map((buch) => ({
      user_id: userId,
      buch,
      order_id: orderId,
      product_id: p.product_id,
      granted_via: "digistore_ipn",
      revoked_at: null,
    })),
  );
  if (zeilen.length === 0) return null; // Produkt ohne Bücher (z. B. andere Kurse) – nichts zu tun
  const { error: insertError } = await supabaseAdmin
    .from("book_access")
    .upsert(zeilen, { onConflict: "user_id,buch,order_id", ignoreDuplicates: true });
  return insertError ? insertError.message : null;
}
const REVOKE_EVENTS = new Set(["last_paid_day", "on_refund", "on_chargeback"]);

/**
 * Berechnet die SHA512-Signatur exakt nach Digistore24s eigenem Referenzverfahren:
 * Parameter (außer sha_sign) case-sensitiv alphabetisch sortieren, leere Werte
 * überspringen, "KEY=VALUE<passphrase>" aneinanderhängen, SHA512 hashen, GROSS schreiben.
 */
async function verifyDigistoreSignature(
  passphrase: string,
  params: Record<string, string>,
): Promise<boolean> {
  const provided = params["sha_sign"];
  if (!provided) return false;

  const entries = Object.entries(params).filter(([key, value]) => {
    if (key === "sha_sign" || key === "SHASIGN") return false;
    return value !== undefined && value !== null && value !== "";
  });
  entries.sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));

  let shaString = "";
  for (const [key, value] of entries) {
    shaString += `${key}=${value}${passphrase}`;
  }

  const digestBuffer = await crypto.subtle.digest("SHA-512", new TextEncoder().encode(shaString));
  const digestHex = Array.from(new Uint8Array(digestBuffer))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");

  return digestHex.toUpperCase() === provided.toUpperCase();
}

export const Route = createFileRoute("/api/digistore-ipn")({
  server: {
    handlers: {
      POST: async ({ request }) => {
        const passphrase = process.env["DIGISTORE_SHA_PASSPHRASE"];
        const supabaseUrl = process.env["SUPABASE_URL"];
        const serviceRoleKey = process.env["SUPABASE_SERVICE_ROLE_KEY"];

        if (!passphrase || !supabaseUrl || !serviceRoleKey) {
          console.error("[digistore-ipn] Fehlende Env-Variable(n)");
          return new Response("Server missing env", { status: 500 });
        }

        const contentType = request.headers.get("content-type") ?? "";
        let params: Record<string, string> = {};
        if (contentType.includes("application/x-www-form-urlencoded")) {
          const bodyText = await request.text();
          params = Object.fromEntries(new URLSearchParams(bodyText));
        } else {
          const url = new URL(request.url);
          params = Object.fromEntries(url.searchParams);
        }

        const supabaseAdmin = createClient(supabaseUrl, serviceRoleKey, {
          auth: { persistSession: false, autoRefreshToken: false },
        });

        const signatureValid = await verifyDigistoreSignature(passphrase, params);
        const event = params["event"] ?? null;

        await supabaseAdmin.from("digistore_ipn_log").insert({
          order_id: params["order_id"] ?? null,
          email: params["email"] ?? params["buyer_email"] ?? null,
          event,
          signature_valid: signatureValid,
          payload: params,
        });

        if (!signatureValid) {
          console.warn("[digistore-ipn] Ungültige Signatur", { order_id: params["order_id"] });
          return new Response("Invalid signature", { status: 401 });
        }

        const orderId = params["order_id"];
        const apiMode = params["api_mode"]; // 'live' oder 'test'

        // Testbestellungen protokollieren wir (s.o.), aber nie in echte
        // Freischaltungen/Sperren umsetzen.
        if (apiMode === "test") {
          return new Response("OK");
        }

        if (event && REVOKE_EVENTS.has(event)) {
          if (!orderId) {
            return new Response("OK"); // nichts zuzuordnen, aber kein Fehler
          }
          const { error: revokeError } = await supabaseAdmin
            .from("user_access")
            .update({ has_access: false, revoked_at: new Date().toISOString() })
            .eq("digistore_order_id", orderId);
          if (revokeError) {
            console.error("[digistore-ipn] Zugriffsentzug fehlgeschlagen", revokeError.message);
            return new Response(`DB error: ${revokeError.message}`, { status: 500 });
          }
          // PPS Books: Buch-Rechte dieser Bestellung ebenfalls entziehen
          const { error: bookRevokeError } = await supabaseAdmin
            .from("book_access")
            .update({ revoked_at: new Date().toISOString() })
            .eq("order_id", orderId)
            .is("revoked_at", null);
          if (bookRevokeError) {
            console.error("[digistore-ipn] Buch-Entzug fehlgeschlagen", bookRevokeError.message);
            return new Response(`DB error: ${bookRevokeError.message}`, { status: 500 });
          }
          // v6: neue Kauf-Liste – nur protokollieren, wenn es schiefgeht
          const { error: kaufRevokeError } = await supabaseAdmin
            .from("pps_kaeufe")
            .update({ status: "zurueckgezogen", zurueck_at: new Date().toISOString(), geaendert_at: new Date().toISOString() })
            .eq("order_id", orderId)
            .eq("status", "aktiv");
          if (kaufRevokeError) console.error("[digistore-ipn] pps_kaeufe Entzug fehlgeschlagen", kaufRevokeError.message);
          return new Response("OK");
        }

        if (!event || !GRANT_EVENTS.has(event)) {
          // Alle anderen Ereignisse (on_payment_missed, on_rebill_cancelled,
          // on_rebill_resumed, ...): bewusst keine Aktion, nur bestätigen.
          return new Response("OK");
        }

        const email = params["email"] ?? params["buyer_email"];
        if (!email || !orderId) {
          console.error("[digistore-ipn] email oder order_id fehlt im Payload");
          return new Response("Missing email/order_id", { status: 400 });
        }

        const { data: existingOrder } = await supabaseAdmin
          .from("user_access")
          .select("id, user_id")
          .eq("digistore_order_id", orderId)
          .maybeSingle();
        if (existingOrder) {
          // Meldung kam doppelt – Buch-Rechte trotzdem sicherstellen (falls beim ersten Mal fehlgeschlagen)
          const fehler = await buchRechteEintragen(supabaseAdmin, existingOrder.user_id, orderId, params);
          if (fehler) {
            console.error("[digistore-ipn] Buch-Rechte fehlgeschlagen", fehler);
            return new Response(`DB error: ${fehler}`, { status: 500 });
          }
          // v6: Verlängerung/Wiederholung auch in der neuen Kauf-Liste sicherstellen
          const kaufFehlerAlt = await kaufListeEintragen(supabaseAdmin, existingOrder.user_id, orderId, email, params);
          if (kaufFehlerAlt) console.error("[digistore-ipn] pps_kaeufe fehlgeschlagen", kaufFehlerAlt);
          return new Response("OK");
        }

        // v5: Konto direkt per Mail suchen (keine 1.000er-Grenze mehr)
        const kontoSuchen = async (): Promise<{ id: string | null; fehler: string | null }> => {
          const { data, error } = await supabaseAdmin.rpc("pps_konto_id_per_mail", { p_email: email });
          return { id: (data as string | null) ?? null, fehler: error ? error.message : null };
        };

        const gefunden = await kontoSuchen();
        if (gefunden.fehler) {
          console.error("[digistore-ipn] Konto-Suche fehlgeschlagen", gefunden.fehler);
          return new Response("User lookup failed", { status: 500 });
        }

        let userId: string;
        if (gefunden.id) {
          userId = gefunden.id;
        } else {
          const { data: invited, error: inviteError } = await supabaseAdmin.auth.admin.inviteUserByEmail(
            email,
            { redirectTo: ACTIVATION_REDIRECT_URL },
          );
          if (inviteError || !invited?.user) {
            // Falls das Konto genau in diesem Moment entstanden ist: noch einmal suchen
            const nochmal = await kontoSuchen();
            if (!nochmal.id) {
              console.error("[digistore-ipn] Einladung fehlgeschlagen", inviteError?.message);
              return new Response(`Invite failed: ${inviteError?.message ?? "unknown"}`, { status: 500 });
            }
            userId = nochmal.id;
          } else {
            userId = invited.user.id;
          }
        }

        const { error: upsertError } = await supabaseAdmin.from("user_access").upsert(
          {
            user_id: userId,
            has_access: true,
            digistore_order_id: orderId,
            digistore_product_id: params["product_id"] ?? null,
            granted_via: "digistore_ipn",
            granted_at: new Date().toISOString(),
            revoked_at: null,
          },
          { onConflict: "user_id" },
        );

        if (upsertError) {
          console.error("[digistore-ipn] user_access upsert fehlgeschlagen", upsertError.message);
          return new Response(`DB error: ${upsertError.message}`, { status: 500 });
        }

        // PPS Books: Buch-Rechte je gekauftem Produkt
        const buchFehler = await buchRechteEintragen(supabaseAdmin, userId, orderId, params);
        if (buchFehler) {
          console.error("[digistore-ipn] Buch-Rechte fehlgeschlagen", buchFehler);
          return new Response(`DB error: ${buchFehler}`, { status: 500 });
        }

        // v6: neue Kauf-Liste (Fehler nur protokollieren, Freischaltung oben ist schon erledigt)
        const kaufFehler = await kaufListeEintragen(supabaseAdmin, userId, orderId, email, params);
        if (kaufFehler) console.error("[digistore-ipn] pps_kaeufe fehlgeschlagen", kaufFehler);

        return new Response("OK");
      },
    },
  },
});
