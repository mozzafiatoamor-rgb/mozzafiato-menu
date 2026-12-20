-- ============================================================
--  MOZZAFIATO · Tómbola — Premio de CONSOLACIÓN
--  Correr UNA vez en Supabase → SQL Editor → Run (después de las anteriores).
--  Aditivo: no rompe lo existente.
-- ============================================================

-- 1) Columna: premio que se entrega cuando tocaría "sin premio"
alter table public.tomb_config add column if not exists premio_consolacion uuid;
alter table public.tomb_ganadores add column if not exists consolacion boolean not null default false;

-- 2) Sorteo: si no gana nada y hay consolación disponible, la entrega (con código)
create or replace function public.tomb_jugar(p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t public.tomb_tickets; cfg public.tomb_config; i int; dec numeric;
        niv jsonb; pesos jsonb; wg numeric; wm numeric; wc numeric; wn numeric; tot numeric;
        catpick text; r numeric; acc numeric := 0; chosen public.tomb_premios; forced public.tomb_premios;
        cons public.tomb_premios; cod text; rest int; has_prize boolean := false; is_cons boolean := false;
begin
  perform public.tomb_touch_reset();
  select * into t from public.tomb_tickets where codigo = upper(trim(p_codigo)) for update;
  if t is null then return jsonb_build_object('error','TICKET_NO_EXISTE'); end if;
  if t.jugadas_usadas >= t.jugadas_total then return jsonb_build_object('error','SIN_JUGADAS_RESTANTES'); end if;
  select * into cfg from public.tomb_config where id = 1;
  i := t.jugadas_usadas;
  rest := t.jugadas_total - (t.jugadas_usadas + 1);

  -- (a) premio dirigido
  if t.premio_forzado is not null then
    select * into forced from public.tomb_premios where id = t.premio_forzado;
    update public.tomb_tickets set jugadas_usadas = jugadas_usadas + 1, premio_forzado = null where id = t.id;
    if forced.id is not null and (forced.stock_max = 0 or forced.stock_left > 0) then
      chosen := forced; has_prize := true;
    end if;
  else
    -- (b) pesos por categoría según nivel
    niv := coalesce(cfg.niveles -> t.nivel, cfg.niveles -> 'normal');
    pesos := niv -> 'pesos';
    wg := coalesce((pesos->>'grande')::numeric,0);
    wm := coalesce((pesos->>'mediano')::numeric,0);
    wc := coalesce((pesos->>'chico')::numeric,0);
    wn := coalesce((pesos->>'none')::numeric,0);
    -- (c) primera jugada fuerte
    if cfg.decay_on and i > 0 then
      dec := power(coalesce(cfg.decay,0.5), i); wg := wg * dec; wm := wm * dec;
    end if;
    -- (d) anular categorías sin stock
    if not exists(select 1 from public.tomb_premios where activo and peso>0 and tamano='grande'  and (stock_max=0 or stock_left>0)) then wg := 0; end if;
    if not exists(select 1 from public.tomb_premios where activo and peso>0 and tamano='mediano' and (stock_max=0 or stock_left>0)) then wm := 0; end if;
    if not exists(select 1 from public.tomb_premios where activo and peso>0 and tamano='chico'   and (stock_max=0 or stock_left>0)) then wc := 0; end if;

    update public.tomb_tickets set jugadas_usadas = jugadas_usadas + 1 where id = t.id;

    tot := wg + wm + wc + wn;
    if tot > 0 then
      r := random() * tot;
      if    r < wg then catpick := 'grande';
      elsif r < wg+wm then catpick := 'mediano';
      elsif r < wg+wm+wc then catpick := 'chico';
      else  catpick := null; end if;
      if catpick is not null then
        select coalesce(sum(peso),0) into tot from public.tomb_premios
          where activo and peso>0 and tamano=catpick and (stock_max=0 or stock_left>0);
        if tot > 0 then
          r := random() * tot; acc := 0;
          for chosen in select * from public.tomb_premios
                        where activo and peso>0 and tamano=catpick and (stock_max=0 or stock_left>0)
                        order by orden, creado_en loop
            acc := acc + chosen.peso; if r < acc then has_prize := true; exit; end if;
          end loop;
        end if;
      end if;
    end if;
  end if;

  -- (e) consolación si no ganó nada
  if not has_prize and cfg.premio_consolacion is not null then
    select * into cons from public.tomb_premios where id = cfg.premio_consolacion;
    if cons.id is not null and cons.activo and (cons.stock_max = 0 or cons.stock_left > 0) then
      chosen := cons; has_prize := true; is_cons := true;
    end if;
  end if;

  -- (f) sin premio
  if not has_prize then
    return jsonb_build_object('win', false, 'label', cfg.no_premio_label, 'restantes', rest);
  end if;

  -- (f2) consolacion: se REGISTRA para caja, pero el cliente no recibe codigo ni comparte
  if is_cons then
    if chosen.stock_max > 0 then
      update public.tomb_premios set stock_left = greatest(0, stock_left-1) where id = chosen.id;
    end if;
    loop cod := public.tomb_gen_code('MZ8');
      begin insert into public.tomb_ganadores(codigo,premio_id,premio_nombre,emoji,ticket_id,consolacion)
             values (cod, chosen.id, chosen.nombre, chosen.emoji, t.id, true); exit;
      exception when unique_violation then end;
    end loop;
    return jsonb_build_object('win', true, 'premio', chosen.nombre, 'emoji', chosen.emoji, 'consolacion', true, 'restantes', rest);
  end if;

  -- (g) otorgar (descontar stock + registrar ganador con código)
  if chosen.stock_max > 0 then
    update public.tomb_premios set stock_left = greatest(0, stock_left-1) where id = chosen.id;
  end if;
  loop cod := public.tomb_gen_code('MZ8');
    begin insert into public.tomb_ganadores(codigo,premio_id,premio_nombre,emoji,ticket_id)
           values (cod, chosen.id, chosen.nombre, chosen.emoji, t.id); exit;
    exception when unique_violation then end;
  end loop;
  return jsonb_build_object('win', true, 'premio', chosen.nombre, 'emoji', chosen.emoji,
    'codigo', cod, 'require_code', cfg.require_code, 'restantes', rest);
end $$;

-- 3) Guardar: incluye premio_consolacion (vacío = ninguno) y conserva tramos/niveles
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
    premio_consolacion = case when p ? 'premio_consolacion'
                              then nullif(p->>'premio_consolacion','')::uuid
                              else premio_consolacion end,
    updated_at      = now()
  where id = 1;
  return public.tomb_admin_get();
end $$;

grant execute on function public.tomb_jugar(text)        to anon, authenticated;
grant execute on function public.tomb_config_set(jsonb)  to authenticated;
