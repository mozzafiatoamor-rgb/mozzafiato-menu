// MOZZAFIATO · Tómbola — Edge Function: jugadas desde ticket real de Loyverse
// Despliega en Supabase y define el secreto LOYVERSE_TOKEN.
// (SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY los inyecta Supabase solo.)

import { serve } from "https://deno.land/std@0.168.0/http/server.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json" },
  });
}

serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "METODO" }, 405);

  const LOYVERSE_TOKEN = Deno.env.get("LOYVERSE_TOKEN");
  const SB_URL = Deno.env.get("SUPABASE_URL");
  const SB_SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!LOYVERSE_TOKEN || !SB_URL || !SB_SERVICE) return json({ error: "CONFIG" }, 500);

  let payload: any = {};
  try { payload = await req.json(); } catch (_e) { /* body vacío */ }
  const receipt = String(payload.receipt_number ?? "").trim();
  const nombre = payload.nombre ? String(payload.nombre) : null;
  const whatsapp = payload.whatsapp ? String(payload.whatsapp) : null;
  if (!receipt) return json({ error: "FALTA_TICKET" }, 400);

  // 1) Consultar el ticket real en Loyverse
  let total = 0;
  try {
    const lv = await fetch(
      "https://api.loyverse.com/v1.0/receipts?receipt_numbers=" + encodeURIComponent(receipt),
      { headers: { Authorization: "Bearer " + LOYVERSE_TOKEN } },
    );
    if (!lv.ok) return json({ error: "LOYVERSE_ERROR", status: lv.status }, 502);
    const data = await lv.json();
    const r = (data.receipts || [])[0];
    if (!r) return json({ error: "TICKET_NO_ENCONTRADO" }, 200);
    if (r.receipt_type && r.receipt_type !== "SALE") return json({ error: "NO_ES_VENTA" }, 200);
    if (r.cancelled_at) return json({ error: "TICKET_CANCELADO" }, 200);
    total = Number(r.total_money || 0);
  } catch (_e) {
    return json({ error: "LOYVERSE_SIN_CONEXION" }, 502);
  }

  // 2) Crear jugadas (una sola vez por ticket) vía RPC con service_role
  try {
    const rpc = await fetch(SB_URL + "/rest/v1/rpc/tomb_emitir_pos", {
      method: "POST",
      headers: {
        apikey: SB_SERVICE,
        Authorization: "Bearer " + SB_SERVICE,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ p_receipt: receipt, p_total: total, p_nombre: nombre, p_whatsapp: whatsapp }),
    });
    const out = await rpc.json();
    return json(out, rpc.ok ? 200 : 400);
  } catch (_e) {
    return json({ error: "DB_SIN_CONEXION" }, 502);
  }
});
