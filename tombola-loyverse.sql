-- ============================================================
--  MOZZAFIATO · Tómbola — Jugadas desde ticket real de Loyverse
--  Correr UNA vez en Supabase → SQL Editor → Run.
--  La Edge Function 'loyverse-ticket' es la única que puede llamar esta función.
-- ============================================================

-- 1) Guardar el # de ticket de Loyverse en el ticket de tómbola (para no reutilizarlo)
alter table public.tomb_tickets add column if not exists loyverse_receipt text;
create unique index if not exists tomb_tickets_loyverse_uniq
  on public.tomb_tickets(loyverse_receipt) where loyverse_receipt is not null;

-- 2) Crear jugadas a partir del total real (lo llama SOLO la Edge Function, con service_role)
create or replace function public.tomb_emitir_pos(
  p_receipt text, p_total numeric, p_nombre text default null, p_whatsapp text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cfg public.tomb_config; n int; cod text; t public.tomb_tickets; ex public.tomb_tickets;
begin
  if coalesce(trim(p_receipt),'') = '' then return jsonb_build_object('error','FALTA_TICKET'); end if;

  -- ¿ya se usó ese ticket?
  select * into ex from public.tomb_tickets where loyverse_receipt = trim(p_receipt);
  if ex.id is not null then
    return jsonb_build_object('error','TICKET_YA_USADO','codigo',ex.codigo,'jugadas',ex.jugadas_total);
  end if;

  select * into cfg from public.tomb_config where id = 1;

  -- jugadas por tramos (o regla lineal de respaldo), igual que en caja
  if cfg.tramos is not null and jsonb_array_length(cfg.tramos) > 0 then
    select (tr->>'jugadas')::int into n from jsonb_array_elements(cfg.tramos) tr
      where (tr->>'min')::numeric <= p_total order by (tr->>'min')::numeric desc limit 1;
    n := coalesce(n, 0);
  elsif cfg.regla_monto > 0 then
    n := floor(p_total / cfg.regla_monto)::int;
  else
    n := 0;
  end if;
  if cfg.regla_tope > 0 and n > cfg.regla_tope then n := cfg.regla_tope; end if;
  if n < 1 then return jsonb_build_object('error','SIN_JUGADAS','total',p_total); end if;

  loop cod := public.tomb_gen_code('JUG');
    begin
      insert into public.tomb_tickets(codigo, jugadas_total, monto, nivel, nombre, whatsapp, loyverse_receipt)
        values (cod, n, p_total, 'normal',
                nullif(trim(coalesce(p_nombre,'')),''), nullif(trim(coalesce(p_whatsapp,'')),''),
                trim(p_receipt))
        returning * into t;
      exit;
    exception when unique_violation then
      if exists(select 1 from public.tomb_tickets where loyverse_receipt = trim(p_receipt)) then
        return jsonb_build_object('error','TICKET_YA_USADO');
      end if;
      -- si fue colisión de código, reintenta el loop
    end;
  end loop;

  return jsonb_build_object('codigo', t.codigo, 'jugadas', t.jugadas_total, 'total', p_total, 'nombre', t.nombre);
end $$;

-- 3) Solo la Edge Function (service_role) puede ejecutarla; el público NO
revoke all on function public.tomb_emitir_pos(text, numeric, text, text) from public, anon, authenticated;
grant execute on function public.tomb_emitir_pos(text, numeric, text, text) to service_role;
