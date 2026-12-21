// MOZZAFIATO · Tómbola — Edge Function: jugadas desde ticket real de Loyverse
// Despliega en Supabase (nombre de función: loyverse-ticket, archivo: index.ts).
// Secreto necesario: LOYVERSE_TOKEN. (SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY los inyecta Supabase.)

import { serve } from "https://deno.land/std@0.168.0/http/server.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });
}

serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "METODO" }, 405);

  const LOYVERSE_TOKEN = Deno.env.get("LOYVERSE_TOKEN");
  const SB_URL = Deno.env.get("SUPABASE_URL");
  const SB_SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!LOYVERSE_TOKEN || !SB_URL || !SB_SERVICE) return json({ error: "CONFIG" }, 500);

  let payload: any = {};
  try { payload = await req.json(); } catch (_e) { /* vacío */ }
  const receipt = String(payload.receipt_number ?? "").trim();
  const nombre = payload.nombre ? String(payload.nombre) : null;
  const whatsapp = payload.whatsapp ? String(payload.whatsapp) : null;
  if (!receipt) return json({ error: "FALTA_TICKET" }, 400);

  // 1) Buscar EXACTAMENTE ese recibo por ruta directa (no por filtro, que Loyverse ignora)
  let r: any = null;
  try {
    const lv = await fetch(
      "https://api.loyverse.com/v1.0/receipts/" + encodeURIComponent(receipt),
      { headers: { Authorization: "Bearer " + LOYVERSE_TOKEN } },
    );
    if (lv.status === 404) return json({ error: "TICKET_NO_ENCONTRADO" }, 200);
    if (!lv.ok) {
      const b = await lv.text();
      return json({ error: "LOYVERSE_ERROR", status: lv.status, detail: b.slice(0, 200) }, 502);
    }
    r = await lv.json();
  } catch (_e) {
    return json({ error: "LOYVERSE_SIN_CONEXION" }, 502);
  }
  if (!r || !r.receipt_number) return json({ error: "TICKET_NO_ENCONTRADO" }, 200);
  if (r.receipt_type && r.receipt_type !== "SALE") return json({ error: "NO_ES_VENTA" }, 200);
  if (r.cancelled_at) return json({ error: "TICKET_CANCELADO" }, 200);
  const total = Number(r.total_money || 0);
  const canonical = String(r.receipt_number); // número oficial, para no reutilizar

  // 2) Crear jugadas (una sola vez por recibo) vía RPC con service_role
  try {
    const rpc = await fetch(SB_URL + "/rest/v1/rpc/tomb_emitir_pos", {
      method: "POST",
      headers: { apikey: SB_SERVICE, Authorization: "Bearer " + SB_SERVICE, "Content-Type": "application/json" },
      body: JSON.stringify({ p_receipt: canonical, p_total: total, p_nombre: nombre, p_whatsapp: whatsapp }),
    });
    const out = await rpc.json();
    return json(out, rpc.ok ? 200 : 400);
  } catch (_e) {
    return json({ error: "DB_SIN_CONEXION" }, 502);
  }
});
