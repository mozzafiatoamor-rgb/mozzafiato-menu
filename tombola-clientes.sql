-- ============================================================
--  MOZZAFIATO · Tómbola — Cliente (nombre + WhatsApp) y premios agrupados
--  Correr UNA vez en Supabase → SQL Editor → Run.
-- ============================================================

-- 1) Datos del cliente en el ticket
alter table public.tomb_tickets add column if not exists nombre   text;
alter table public.tomb_tickets add column if not exists whatsapp text;

-- 2) Emitir con nombre/whatsapp (reemplaza la versión anterior)
drop function if exists public.tomb_emitir(text, numeric, int, text, uuid);
create or replace function public.tomb_emitir(
  p_pin text, p_monto numeric default null, p_jugadas int default null,
  p_nivel text default 'normal', p_forzado uuid default null,
  p_nombre text default null, p_whatsapp text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cfg public.tomb_config; n int; cod text; t public.tomb_tickets;
begin
  if not coalesce(public.don_caja_pin_ok(p_pin), false) then return jsonb_build_object('error','PIN_INCORRECTO'); end if;
  select * into cfg from public.tomb_config where id = 1;
  if p_jugadas is not null and p_jugadas > 0 then n := p_jugadas;
  elsif p_monto is not null then
    if cfg.tramos is not null and jsonb_array_length(cfg.tramos) > 0 then
      select (tr->>'jugadas')::int into n from jsonb_array_elements(cfg.tramos) tr
        where (tr->>'min')::numeric <= p_monto order by (tr->>'min')::numeric desc limit 1;
      n := coalesce(n, 0);
    elsif cfg.regla_monto > 0 then n := floor(p_monto / cfg.regla_monto)::int;
    else n := 0; end if;
  else n := 0; end if;
  if cfg.regla_tope > 0 and n > cfg.regla_tope then n := cfg.regla_tope; end if;
  if n < 1 then return jsonb_build_object('error','SIN_JUGADAS'); end if;
  loop cod := public.tomb_gen_code('JUG');
    begin insert into public.tomb_tickets(codigo, jugadas_total, monto, nivel, premio_forzado, nombre, whatsapp)
           values (cod, n, p_monto, coalesce(p_nivel,'normal'), p_forzado,
                   nullif(trim(coalesce(p_nombre,'')),''), nullif(trim(coalesce(p_whatsapp,'')),''))
           returning * into t; exit;
    exception when unique_violation then end;
  end loop;
  return jsonb_build_object('codigo', t.codigo, 'jugadas', t.jugadas_total, 'monto', t.monto,
                            'nivel', t.nivel, 'nombre', t.nombre, 'whatsapp', t.whatsapp);
end $$;

-- 3) Consultar cliente: por código de ticket (JUG-) o de premio (MZ8-); devuelve TODOS sus premios
create or replace function public.tomb_cliente_consultar(p_pin text, p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t public.tomb_tickets; g public.tomb_ganadores; prem jsonb; cc text;
begin
  if not coalesce(public.don_caja_pin_ok(p_pin), false) then return jsonb_build_object('error','PIN_INCORRECTO'); end if;
  cc := upper(trim(p_codigo));
  select * into t from public.tomb_tickets where codigo = cc;
  if t.id is null then
    select * into g from public.tomb_ganadores where codigo = cc;
    if g.id is null then return jsonb_build_object('error','NO_EXISTE'); end if;
    if g.ticket_id is not null then select * into t from public.tomb_tickets where id = g.ticket_id; end if;
  end if;
  if t.id is not null then
    select coalesce(jsonb_agg(jsonb_build_object('codigo',x.codigo,'premio',x.premio_nombre,'emoji',x.emoji,
             'entregado',x.entregado,'entregado_en',x.entregado_en,'ganado_en',x.ganado_en,'consolacion',x.consolacion) order by x.ganado_en), '[]'::jsonb)
      into prem from public.tomb_ganadores x where x.ticket_id = t.id;
    return jsonb_build_object('ticket', t.codigo, 'nombre', t.nombre, 'whatsapp', t.whatsapp, 'premios', prem);
  else
    return jsonb_build_object('ticket', null, 'nombre', null, 'whatsapp', null,
      'premios', jsonb_build_array(jsonb_build_object('codigo',g.codigo,'premio',g.premio_nombre,'emoji',g.emoji,
                   'entregado',g.entregado,'entregado_en',g.entregado_en,'ganado_en',g.ganado_en,'consolacion',g.consolacion)));
  end if;
end $$;

grant execute on function public.tomb_emitir(text, numeric, int, text, uuid, text, text) to anon, authenticated;
grant execute on function public.tomb_cliente_consultar(text, text) to authenticated;
