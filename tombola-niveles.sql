-- ============================================================
--  MOZZAFIATO · Tómbola — Fase 3: tamaños, niveles y 1ª jugada fuerte
--  Correr UNA vez en Supabase → SQL Editor → Run (después de tombola.sql).
--  Es aditivo: la tómbola actual sigue funcionando mientras no subas la
--  nueva pantalla.
-- ============================================================

-- 1) Columnas nuevas (seguras, con valor por defecto)
alter table public.tomb_premios  add column if not exists tamano text not null default 'mediano'; -- chico | mediano | grande
alter table public.tomb_tickets  add column if not exists nivel text not null default 'normal';
alter table public.tomb_tickets  add column if not exists premio_forzado uuid;
alter table public.tomb_config    add column if not exists decay_on boolean not null default true;
alter table public.tomb_config    add column if not exists decay numeric not null default 0.5;
alter table public.tomb_config    add column if not exists niveles jsonb not null default '{
  "normal":{"label":"Normal","pesos":{"grande":5,"mediano":20,"chico":50,"none":25}},
  "vip":{"label":"VIP","pesos":{"grande":25,"mediano":40,"chico":25,"none":10}},
  "premium":{"label":"Premium","pesos":{"grande":55,"mediano":30,"chico":15,"none":0}}
}'::jsonb;

-- 2) Lectura pública: incluir tamaño en premios
create or replace function public.tomb_config_get()
returns jsonb language plpgsql security definer set search_path = public as $$
declare cfg jsonb; prem jsonb;
begin
  perform public.tomb_touch_reset();
  select to_jsonb(c) into cfg from public.tomb_config c where id = 1;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id',id,'nombre',nombre,'emoji',emoji,'peso',peso,'tamano',tamano,
           'stock_max',stock_max,'stock_left',stock_left
         ) order by orden, creado_en), '[]'::jsonb)
    into prem from public.tomb_premios where activo;
  return jsonb_build_object('config', cfg, 'premios', prem);
end $$;

-- 3) Núcleo del sorteo: nivel + tamaño + decaimiento + premio forzado
create or replace function public.tomb_jugar(p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t public.tomb_tickets; cfg public.tomb_config; i int; dec numeric;
        niv jsonb; pesos jsonb; wg numeric; wm numeric; wc numeric; wn numeric; tot numeric;
        catpick text; r numeric; acc numeric := 0; chosen public.tomb_premios; forced public.tomb_premios;
        cod text; rest int;
begin
  perform public.tomb_touch_reset();
  select * into t from public.tomb_tickets where codigo = upper(trim(p_codigo)) for update;
  if t is null then return jsonb_build_object('error','TICKET_NO_EXISTE'); end if;
  if t.jugadas_usadas >= t.jugadas_total then return jsonb_build_object('error','SIN_JUGADAS_RESTANTES'); end if;
  select * into cfg from public.tomb_config where id = 1;
  i := t.jugadas_usadas;                 -- índice 0 = primera jugada
  rest := t.jugadas_total - (t.jugadas_usadas + 1);

  -- (a) premio forzado para este cliente (dirigido desde caja)
  if t.premio_forzado is not null then
    select * into forced from public.tomb_premios where id = t.premio_forzado;
    update public.tomb_tickets set jugadas_usadas = jugadas_usadas + 1, premio_forzado = null where id = t.id;
    if forced.id is not null and (forced.stock_max = 0 or forced.stock_left > 0) then
      if forced.stock_max > 0 then update public.tomb_premios set stock_left = greatest(0, stock_left-1) where id = forced.id; end if;
      loop cod := public.tomb_gen_code('MZ8');
        begin insert into public.tomb_ganadores(codigo,premio_id,premio_nombre,emoji,ticket_id)
               values (cod, forced.id, forced.nombre, forced.emoji, t.id); exit;
        exception when unique_violation then end;
      end loop;
      return jsonb_build_object('win',true,'premio',forced.nombre,'emoji',forced.emoji,'codigo',cod,'require_code',cfg.require_code,'restantes',rest);
    end if;
    return jsonb_build_object('win',false,'label',cfg.no_premio_label,'restantes',rest);
  end if;

  -- (b) pesos por categoría según el nivel del ticket
  niv := coalesce(cfg.niveles -> t.nivel, cfg.niveles -> 'normal');
  pesos := niv -> 'pesos';
  wg := coalesce((pesos->>'grande')::numeric,0);
  wm := coalesce((pesos->>'mediano')::numeric,0);
  wc := coalesce((pesos->>'chico')::numeric,0);
  wn := coalesce((pesos->>'none')::numeric,0);

  -- (c) primera jugada fuerte: baja grande/mediano en jugadas posteriores
  if cfg.decay_on and i > 0 then
    dec := power(coalesce(cfg.decay,0.5), i);
    wg := wg * dec; wm := wm * dec;
  end if;

  -- (d) anular categorías sin premios disponibles
  if not exists(select 1 from public.tomb_premios where activo and peso>0 and tamano='grande'  and (stock_max=0 or stock_left>0)) then wg := 0; end if;
  if not exists(select 1 from public.tomb_premios where activo and peso>0 and tamano='mediano' and (stock_max=0 or stock_left>0)) then wm := 0; end if;
  if not exists(select 1 from public.tomb_premios where activo and peso>0 and tamano='chico'   and (stock_max=0 or stock_left>0)) then wc := 0; end if;

  update public.tomb_tickets set jugadas_usadas = jugadas_usadas + 1 where id = t.id;

  tot := wg + wm + wc + wn;
  if tot <= 0 then return jsonb_build_object('win',false,'label',cfg.no_premio_label,'restantes',rest); end if;
  r := random() * tot;
  if    r < wg then catpick := 'grande';
  elsif r < wg+wm then catpick := 'mediano';
  elsif r < wg+wm+wc then catpick := 'chico';
  else  catpick := null; end if;                 -- sin premio
  if catpick is null then return jsonb_build_object('win',false,'label',cfg.no_premio_label,'restantes',rest); end if;

  -- (e) elegir premio dentro de la categoría, por su peso individual
  select coalesce(sum(peso),0) into tot from public.tomb_premios
    where activo and peso>0 and tamano=catpick and (stock_max=0 or stock_left>0);
  if tot <= 0 then return jsonb_build_object('win',false,'label',cfg.no_premio_label,'restantes',rest); end if;
  r := random() * tot; acc := 0;
  for chosen in select * from public.tomb_premios
                where activo and peso>0 and tamano=catpick and (stock_max=0 or stock_left>0)
                order by orden, creado_en loop
    acc := acc + chosen.peso; if r < acc then exit; end if;
  end loop;
  if chosen.stock_max > 0 then update public.tomb_premios set stock_left = greatest(0, stock_left-1) where id = chosen.id; end if;
  loop cod := public.tomb_gen_code('MZ8');
    begin insert into public.tomb_ganadores(codigo,premio_id,premio_nombre,emoji,ticket_id)
           values (cod, chosen.id, chosen.nombre, chosen.emoji, t.id); exit;
    exception when unique_violation then end;
  end loop;
  return jsonb_build_object('win',true,'premio',chosen.nombre,'emoji',chosen.emoji,'codigo',cod,'require_code',cfg.require_code,'restantes',rest);
end $$;

-- 4) Emitir con nivel y (opcional) premio forzado
drop function if exists public.tomb_emitir(text, numeric, int);
create or replace function public.tomb_emitir(p_pin text, p_monto numeric default null, p_jugadas int default null, p_nivel text default 'normal', p_forzado uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cfg public.tomb_config; n int; cod text; t public.tomb_tickets;
begin
  if not coalesce(public.don_caja_pin_ok(p_pin), false) then return jsonb_build_object('error','PIN_INCORRECTO'); end if;
  select * into cfg from public.tomb_config where id = 1;
  if p_jugadas is not null and p_jugadas > 0 then n := p_jugadas;
  elsif p_monto is not null and cfg.regla_monto > 0 then n := floor(p_monto / cfg.regla_monto)::int;
  else n := 0; end if;
  if cfg.regla_tope > 0 and n > cfg.regla_tope then n := cfg.regla_tope; end if;
  if n < 1 then return jsonb_build_object('error','SIN_JUGADAS'); end if;
  loop cod := public.tomb_gen_code('JUG');
    begin insert into public.tomb_tickets(codigo, jugadas_total, monto, nivel, premio_forzado)
           values (cod, n, p_monto, coalesce(p_nivel,'normal'), p_forzado) returning * into t; exit;
    exception when unique_violation then end;
  end loop;
  return jsonb_build_object('codigo', t.codigo, 'jugadas', t.jugadas_total, 'monto', t.monto, 'nivel', t.nivel);
end $$;

-- 5) Admin: guardar tamaño, niveles y decaimiento
create or replace function public.tomb_premio_upsert(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pid uuid;
begin
  perform public.tomb_admin_guard();
  if (p ? 'id') and coalesce(p->>'id','') <> '' then
    pid := (p->>'id')::uuid;
    update public.tomb_premios set
      nombre    = coalesce(p->>'nombre', nombre),
      emoji     = coalesce(p->>'emoji', emoji),
      tamano    = coalesce(p->>'tamano', tamano),
      peso      = coalesce((p->>'peso')::numeric, peso),
      stock_max = coalesce((p->>'stock_max')::int, stock_max),
      stock_left= case
                    when (p ? 'stock_left') then (p->>'stock_left')::int
                    when (p ? 'stock_max') and (p->>'stock_max')::int > 0 and stock_left = 0 then (p->>'stock_max')::int
                    when (p ? 'stock_max') and (p->>'stock_max')::int = 0 then 0
                    else stock_left end,
      activo    = coalesce((p->>'activo')::boolean, activo),
      orden     = coalesce((p->>'orden')::int, orden)
    where id = pid;
  else
    insert into public.tomb_premios(nombre, emoji, tamano, peso, stock_max, stock_left, orden)
      values (p->>'nombre', coalesce(p->>'emoji','🎁'), coalesce(p->>'tamano','mediano'),
              coalesce((p->>'peso')::numeric,10), coalesce((p->>'stock_max')::int,0),
              coalesce((p->>'stock_max')::int,0), coalesce((p->>'orden')::int,0))
      returning id into pid;
  end if;
  return public.tomb_admin_get();
end $$;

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
    updated_at      = now()
  where id = 1;
  return public.tomb_admin_get();
end $$;

grant execute on function public.tomb_emitir(text, numeric, int, text, uuid) to anon, authenticated;

-- Listo. Recuerda subir la nueva pantalla (tombola.html de la rama) para usar estas opciones.
