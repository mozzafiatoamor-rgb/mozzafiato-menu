-- ============================================================
-- TÓMBOLA — Borrar códigos de ganadores (admin)
-- Correr en Supabase. Mismo patrón de seguridad que tomb_premio_del.
-- ============================================================

-- Borrar un código de ganador por su código
create or replace function public.tomb_ganador_del(p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  delete from public.tomb_ganadores where codigo = upper(trim(p_codigo));
  return jsonb_build_object('ok', true);
end $$;

-- Borrar TODOS los ganadores (para limpiar pruebas)
create or replace function public.tomb_ganadores_clear()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  delete from public.tomb_ganadores;
  return jsonb_build_object('ok', true);
end $$;

grant execute on function public.tomb_ganador_del(text) to authenticated;
grant execute on function public.tomb_ganadores_clear()  to authenticated;
