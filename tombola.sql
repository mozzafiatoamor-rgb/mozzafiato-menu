-- ============================================================
--  MOZZAFIATO · Tómbola 8º aniversario — backend en Supabase (NUBE)
--  Correr UNA vez en: Supabase → SQL Editor → New query → Run
--  Reutiliza la seguridad de Donativos ya instalada:
--    · don_es_admin()        → admin autenticado (configurar premios)
--    · don_caja_pin_ok(p_pin)→ PIN de caja (emitir jugadas y canjear)
--  Si alguna de esas funciones no existiera, corre antes donativos.sql.
-- ============================================================

-- ---------- 1) TABLAS ----------
create table if not exists public.tomb_config (
  id              int primary key default 1,
  titulo          text not null default '¡Mozzafiato cumple 8 años!',
  subtitulo       text not null default 'Gira, gana y celebra con nosotros · ¡Gracias por tu preferencia!',
  mecanica        text not null default 'ambas',   -- ambas | ruleta | rasp
  require_code    boolean not null default true,
  reset_diario    boolean not null default true,
  regla_monto     numeric not null default 100,    -- $ por jugada (0 = no usar regla por monto)
  regla_tope      int     not null default 0,      -- máx jugadas por ticket (0 = sin tope)
  no_premio_peso  numeric not null default 35,
  no_premio_label text    not null default '¡Sigue participando!',
  last_reset      date,
  updated_at      timestamptz not null default now(),
  constraint tomb_config_singleton check (id = 1)
);
insert into public.tomb_config (id) values (1) on conflict (id) do nothing;

create table if not exists public.tomb_premios (
  id         uuid primary key default gen_random_uuid(),
  nombre     text not null,
  emoji      text not null default '🎁',
  peso       numeric not null default 10,          -- probabilidad relativa
  stock_max  int not null default 0,               -- 0 = ilimitado
  stock_left int not null default 0,
  activo     boolean not null default true,
  orden      int not null default 0,
  creado_en  timestamptz not null default now()
);

create table if not exists public.tomb_tickets (
  id             uuid primary key default gen_random_uuid(),
  codigo         text unique not null,             -- JUG-XXXX (lo da el cajero)
  jugadas_total  int not null default 1,
  jugadas_usadas int not null default 0,
  monto          numeric,                          -- consumo capturado (si fue por monto)
  creado_en      timestamptz not null default now()
);

create table if not exists public.tomb_ganadores (
  id            uuid primary key default gen_random_uuid(),
  codigo        text unique not null,              -- MZ8-XXXX (lo muestra el cliente en caja)
  premio_id     uuid references public.tomb_premios(id) on delete set null,
  premio_nombre text not null,
  emoji         text not null default '🎁',
  ticket_id     uuid references public.tomb_tickets(id) on delete set null,
  ganado_en     timestamptz not null default now(),
  entregado     boolean not null default false,
  entregado_en  timestamptz,
  compartido    boolean not null default false     -- marcó "lo subí a Facebook"
);

-- Nadie toca las tablas directo: todo pasa por funciones SECURITY DEFINER
alter table public.tomb_config    enable row level security;
alter table public.tomb_premios   enable row level security;
alter table public.tomb_tickets   enable row level security;
alter table public.tomb_ganadores enable row level security;

-- ---------- 2) HELPERS ----------
create or replace function public.tomb_gen_code(p_pfx text)
returns text language plpgsql as $$
declare a text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; s text := ''; i int;
begin
  for i in 1..4 loop s := s || substr(a, 1 + floor(random()*length(a))::int, 1); end loop;
  return p_pfx || '-' || s;
end $$;

create or replace function public.tomb_admin_guard()
returns void language plpgsql security definer set search_path = public as $$
begin
  if not coalesce(public.don_es_admin(), false) then
    raise exception 'NO_AUTORIZADO';
  end if;
end $$;

-- Reinicia existencias una vez al día (si reset_diario está activo)
create or replace function public.tomb_touch_reset()
returns void language plpgsql security definer set search_path = public as $$
declare c public.tomb_config;
begin
  select * into c from public.tomb_config where id = 1;
  if c.reset_diario and (c.last_reset is distinct from current_date) then
    update public.tomb_premios set stock_left = stock_max where stock_max > 0;
    update public.tomb_config set last_reset = current_date where id = 1;
  end if;
end $$;

-- ---------- 3) LECTURA PÚBLICA (pantalla de juego) ----------
create or replace function public.tomb_config_get()
returns jsonb language plpgsql security definer set search_path = public as $$
declare cfg jsonb; prem jsonb;
begin
  perform public.tomb_touch_reset();
  select to_jsonb(c) into cfg from public.tomb_config c where id = 1;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id',id,'nombre',nombre,'emoji',emoji,'peso',peso,
           'stock_max',stock_max,'stock_left',stock_left
         ) order by orden, creado_en), '[]'::jsonb)
    into prem from public.tomb_premios where activo;
  return jsonb_build_object('config', cfg, 'premios', prem);
end $$;

create or replace function public.tomb_ticket_get(p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t public.tomb_tickets;
begin
  select * into t from public.tomb_tickets where codigo = upper(trim(p_codigo));
  if t is null then return jsonb_build_object('error','TICKET_NO_EXISTE'); end if;
  return jsonb_build_object('codigo', t.codigo, 'total', t.jugadas_total,
    'usadas', t.jugadas_usadas, 'restantes', t.jugadas_total - t.jugadas_usadas);
end $$;

-- Núcleo: una jugada (sorteo ponderado + stock, atómico, server-side)
create or replace function public.tomb_jugar(p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t public.tomb_tickets; cfg public.tomb_config;
        total numeric; r numeric; acc numeric := 0; seg public.tomb_premios;
        chosen public.tomb_premios; is_win boolean := false; cod text; rest int;
begin
  perform public.tomb_touch_reset();
  select * into t from public.tomb_tickets where codigo = upper(trim(p_codigo)) for update;
  if t is null then return jsonb_build_object('error','TICKET_NO_EXISTE'); end if;
  if t.jugadas_usadas >= t.jugadas_total then return jsonb_build_object('error','SIN_JUGADAS_RESTANTES'); end if;
  select * into cfg from public.tomb_config where id = 1;

  select coalesce(sum(peso),0) into total
    from public.tomb_premios where activo and peso > 0 and (stock_max = 0 or stock_left > 0);
  total := total + greatest(cfg.no_premio_peso, 0);

  update public.tomb_tickets set jugadas_usadas = jugadas_usadas + 1 where id = t.id;
  rest := t.jugadas_total - (t.jugadas_usadas + 1);

  if total <= 0 then
    return jsonb_build_object('win', false, 'label', cfg.no_premio_label, 'restantes', rest);
  end if;

  r := random() * total;
  for seg in select * from public.tomb_premios
             where activo and peso > 0 and (stock_max = 0 or stock_left > 0)
             order by orden, creado_en loop
    acc := acc + seg.peso;
    if r < acc then chosen := seg; is_win := true; exit; end if;
  end loop;

  if not is_win then
    return jsonb_build_object('win', false, 'label', cfg.no_premio_label, 'restantes', rest);
  end if;

  if chosen.stock_max > 0 then
    update public.tomb_premios set stock_left = greatest(0, stock_left - 1) where id = chosen.id;
  end if;

  loop
    cod := public.tomb_gen_code('MZ8');
    begin
      insert into public.tomb_ganadores(codigo, premio_id, premio_nombre, emoji, ticket_id)
        values (cod, chosen.id, chosen.nombre, chosen.emoji, t.id);
      exit;
    exception when unique_violation then end;
  end loop;

  return jsonb_build_object('win', true, 'premio', chosen.nombre, 'emoji', chosen.emoji,
    'codigo', cod, 'require_code', cfg.require_code, 'restantes', rest);
end $$;

-- El cliente marca que compartió su felicitación (opcional, informativo)
create or replace function public.tomb_marcar_compartido(p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update public.tomb_ganadores set compartido = true where codigo = upper(trim(p_codigo));
  return jsonb_build_object('ok', true);
end $$;

-- ---------- 4) CAJA (PIN de caja de Donativos) ----------
-- Emitir jugadas: por monto (regla) o cantidad directa
create or replace function public.tomb_emitir(p_pin text, p_monto numeric, p_jugadas int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cfg public.tomb_config; n int; cod text; t public.tomb_tickets;
begin
  if not coalesce(public.don_caja_pin_ok(p_pin), false) then
    return jsonb_build_object('error','PIN_INCORRECTO'); end if;
  select * into cfg from public.tomb_config where id = 1;
  if p_jugadas is not null and p_jugadas > 0 then
    n := p_jugadas;
  elsif p_monto is not null and cfg.regla_monto > 0 then
    n := floor(p_monto / cfg.regla_monto)::int;
  else
    n := 0;
  end if;
  if cfg.regla_tope > 0 and n > cfg.regla_tope then n := cfg.regla_tope; end if;
  if n < 1 then return jsonb_build_object('error','SIN_JUGADAS'); end if;
  loop
    cod := public.tomb_gen_code('JUG');
    begin
      insert into public.tomb_tickets(codigo, jugadas_total, monto)
        values (cod, n, p_monto) returning * into t;
      exit;
    exception when unique_violation then end;
  end loop;
  return jsonb_build_object('codigo', t.codigo, 'jugadas', t.jugadas_total, 'monto', t.monto);
end $$;

create or replace function public.tomb_canje_consultar(p_pin text, p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g public.tomb_ganadores;
begin
  if not coalesce(public.don_caja_pin_ok(p_pin), false) then
    return jsonb_build_object('error','PIN_INCORRECTO'); end if;
  select * into g from public.tomb_ganadores where codigo = upper(trim(p_codigo));
  if g is null then return jsonb_build_object('error','NO_EXISTE'); end if;
  return jsonb_build_object('codigo', g.codigo, 'premio', g.premio_nombre, 'emoji', g.emoji,
    'ganado_en', g.ganado_en, 'entregado', g.entregado, 'entregado_en', g.entregado_en,
    'compartido', g.compartido);
end $$;

create or replace function public.tomb_canje_marcar(p_pin text, p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g public.tomb_ganadores;
begin
  if not coalesce(public.don_caja_pin_ok(p_pin), false) then
    return jsonb_build_object('error','PIN_INCORRECTO'); end if;
  select * into g from public.tomb_ganadores where codigo = upper(trim(p_codigo)) for update;
  if g is null then return jsonb_build_object('error','NO_EXISTE'); end if;
  if g.entregado then return jsonb_build_object('error','YA_CANJEADO','entregado_en', g.entregado_en); end if;
  update public.tomb_ganadores set entregado = true, entregado_en = now() where id = g.id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- 5) ADMIN (login de Supabase, mismo que Donativos) ----------
create or replace function public.tomb_admin_get()
returns jsonb language plpgsql security definer set search_path = public as $$
declare cfg jsonb; prem jsonb; stats jsonb;
begin
  perform public.tomb_admin_guard();
  perform public.tomb_touch_reset();
  select to_jsonb(c) into cfg from public.tomb_config c where id = 1;
  select coalesce(jsonb_agg(to_jsonb(p) order by p.orden, p.creado_en), '[]'::jsonb)
    into prem from public.tomb_premios p;
  select jsonb_build_object(
           'ganados',   (select count(*) from public.tomb_ganadores),
           'entregados',(select count(*) from public.tomb_ganadores where entregado),
           'hoy',       (select count(*) from public.tomb_ganadores where ganado_en::date = current_date),
           'tickets',   (select count(*) from public.tomb_tickets)
         ) into stats;
  return jsonb_build_object('config', cfg, 'premios', prem, 'stats', stats);
end $$;

create or replace function public.tomb_ganadores_list(p_limit int default 300)
returns jsonb language plpgsql security definer set search_path = public as $$
declare res jsonb;
begin
  perform public.tomb_admin_guard();
  select coalesce(jsonb_agg(to_jsonb(g) order by g.ganado_en desc), '[]'::jsonb)
    into res from (select * from public.tomb_ganadores order by ganado_en desc limit greatest(p_limit,1)) g;
  return res;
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
    updated_at      = now()
  where id = 1;
  return public.tomb_admin_get();
end $$;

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
    insert into public.tomb_premios(nombre, emoji, peso, stock_max, stock_left, orden)
      values (p->>'nombre', coalesce(p->>'emoji','🎁'), coalesce((p->>'peso')::numeric,10),
              coalesce((p->>'stock_max')::int,0), coalesce((p->>'stock_max')::int,0),
              coalesce((p->>'orden')::int,0))
      returning id into pid;
  end if;
  return public.tomb_admin_get();
end $$;

create or replace function public.tomb_premio_del(p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  delete from public.tomb_premios where id = p_id;
  return public.tomb_admin_get();
end $$;

-- ---------- 6) PERMISOS ----------
grant execute on function public.tomb_config_get()                         to anon, authenticated;
grant execute on function public.tomb_ticket_get(text)                     to anon, authenticated;
grant execute on function public.tomb_jugar(text)                          to anon, authenticated;
grant execute on function public.tomb_marcar_compartido(text)              to anon, authenticated;
grant execute on function public.tomb_emitir(text, numeric, int)           to anon, authenticated;
grant execute on function public.tomb_canje_consultar(text, text)          to anon, authenticated;
grant execute on function public.tomb_canje_marcar(text, text)             to anon, authenticated;
grant execute on function public.tomb_admin_get()                          to authenticated;
grant execute on function public.tomb_ganadores_list(int)                  to authenticated;
grant execute on function public.tomb_config_set(jsonb)                    to authenticated;
grant execute on function public.tomb_premio_upsert(jsonb)                 to authenticated;
grant execute on function public.tomb_premio_del(uuid)                     to authenticated;

-- Listo. Las funciones tomb_* ya están disponibles vía /rest/v1/rpc/…
