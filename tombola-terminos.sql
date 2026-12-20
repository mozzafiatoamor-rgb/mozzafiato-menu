-- ============================================================
--  MOZZAFIATO · Tómbola — Términos y condiciones configurables
--  Correr UNA vez en Supabase → SQL Editor → Run (es el config_set más reciente).
-- ============================================================

alter table public.tomb_config add column if not exists terminos text;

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
    terminos        = case when p ? 'terminos' then p->>'terminos' else terminos end,
    updated_at      = now()
  where id = 1;
  return public.tomb_admin_get();
end $$;

grant execute on function public.tomb_config_set(jsonb) to authenticated;
