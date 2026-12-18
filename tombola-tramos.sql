-- ============================================================
--  MOZZAFIATO · Tómbola — Fase 4: jugadas por TRAMOS de consumo
--  Correr UNA vez en Supabase → SQL Editor → Run (después de las anteriores).
--  Aditivo: no rompe lo que ya está en producción.
-- ============================================================

-- 1) Columna de tramos (tabla "desde $X → N jugadas"), con ejemplo por defecto
alter table public.tomb_config add column if not exists tramos jsonb not null default
  '[{"min":100,"jugadas":1},{"min":250,"jugadas":2},{"min":450,"jugadas":3},{"min":700,"jugadas":4},{"min":1000,"jugadas":5}]'::jsonb;

-- 2) Emitir: usa tramos si existen; si no, cae a la regla lineal ($ por jugada)
create or replace function public.tomb_emitir(p_pin text, p_monto numeric default null, p_jugadas int default null, p_nivel text default 'normal', p_forzado uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cfg public.tomb_config; n int; cod text; t public.tomb_tickets;
begin
  if not coalesce(public.don_caja_pin_ok(p_pin), false) then return jsonb_build_object('error','PIN_INCORRECTO'); end if;
  select * into cfg from public.tomb_config where id = 1;

  if p_jugadas is not null and p_jugadas > 0 then
    n := p_jugadas;                                        -- override manual del cajero
  elsif p_monto is not null then
    if cfg.tramos is not null and jsonb_array_length(cfg.tramos) > 0 then
      select (tr->>'jugadas')::int into n
        from jsonb_array_elements(cfg.tramos) tr
        where (tr->>'min')::numeric <= p_monto
        order by (tr->>'min')::numeric desc
        limit 1;                                           -- tramo más alto que alcanza el consumo
      n := coalesce(n, 0);
    elsif cfg.regla_monto > 0 then
      n := floor(p_monto / cfg.regla_monto)::int;          -- respaldo lineal
    else
      n := 0;
    end if;
  else
    n := 0;
  end if;

  if cfg.regla_tope > 0 and n > cfg.regla_tope then n := cfg.regla_tope; end if;
  if n < 1 then return jsonb_build_object('error','SIN_JUGADAS'); end if;

  loop cod := public.tomb_gen_code('JUG');
    begin insert into public.tomb_tickets(codigo, jugadas_total, monto, nivel, premio_forzado)
           values (cod, n, p_monto, coalesce(p_nivel,'normal'), p_forzado) returning * into t; exit;
    exception when unique_violation then end;
  end loop;
  return jsonb_build_object('codigo', t.codigo, 'jugadas', t.jugadas_total, 'monto', t.monto, 'nivel', t.nivel);
end $$;

-- 3) Guardar tramos desde el panel
create or replace function public.tomb_config_set(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  update public.tomb_config set
    titulo          = coalesce(p->>'titulo', titulo),
    subtitulo       = coalesce(p->>'subtitulo', subtitulo),
    mecanica        = coalesce(p->>'mecanica', mecanica),
    require_code    = coalesce((p->>'require_code')::boolean, require_code),
    reset_diario    = coalesce((p->>'reset_diario')::boolean, reset_diario),
    regla_monto     = coalesce((p->>'regla_monto')::numeric, regla_monto),
    regla_tope      = coalesce((p->>'regla_tope')::int, regla_tope),
    no_premio_peso  = coalesce((p->>'no_premio_peso')::numeric, no_premio_peso),
    no_premio_label = coalesce(p->>'no_premio_label', no_premio_label),
    decay_on        = coalesce((p->>'decay_on')::boolean, decay_on),
    decay           = coalesce((p->>'decay')::numeric, decay),
    niveles         = coalesce(p->'niveles', niveles),
    tramos          = coalesce(p->'tramos', tramos),
    updated_at      = now()
  where id = 1;
  return public.tomb_admin_get();
end $$;

-- Listo. Recuerda subir la nueva pantalla (tombola.html de la rama) para editar los tramos.
