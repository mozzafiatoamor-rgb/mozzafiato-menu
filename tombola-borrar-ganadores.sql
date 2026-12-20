-- ============================================================
-- TÓMBOLA — Borrar códigos de ganadores (admin)
-- Correr en Supabase. (Re-correr si ya lo habías corrido: reemplaza las funciones.)
-- ============================================================

-- Borrar un código por su código
create or replace function public.tomb_ganador_del(p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  delete from public.tomb_ganadores where codigo = upper(trim(p_codigo));
  return jsonb_build_object('ok', true);
end $$;

-- Borrar varios (seleccionados)
create or replace function public.tomb_ganadores_del_many(p_codigos text[])
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  delete from public.tomb_ganadores
   where codigo = any (select upper(trim(x)) from unnest(p_codigos) as x);
  return jsonb_build_object('ok', true);
end $$;

-- Borrar TODOS (con WHERE para evitar bloqueo de 'delete sin where')
create or replace function public.tomb_ganadores_clear()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  delete from public.tomb_ganadores where id is not null;
  return jsonb_build_object('ok', true);
end $$;

grant execute on function public.tomb_ganador_del(text)        to authenticated;
grant execute on function public.tomb_ganadores_del_many(text[]) to authenticated;
grant execute on function public.tomb_ganadores_clear()        to authenticated;
