-- ============================================================
-- TÓMBOLA — Borrar códigos de ganadores (admin) + reponer stock
-- Correr en Supabase. (Re-correr para actualizar las funciones.)
-- ============================================================

-- Borrar un código (devuelve 1 al stock de su premio)
create or replace function public.tomb_ganador_del(p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  update public.tomb_premios pr
     set stock_left = least(pr.stock_max, pr.stock_left + 1)
    from public.tomb_ganadores g
   where g.codigo = upper(trim(p_codigo)) and g.premio_id = pr.id and pr.stock_max > 0;
  delete from public.tomb_ganadores where codigo = upper(trim(p_codigo));
  return jsonb_build_object('ok', true);
end $$;

-- Borrar varios (devuelve al stock lo de cada premio)
create or replace function public.tomb_ganadores_del_many(p_codigos text[])
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  update public.tomb_premios pr
     set stock_left = least(pr.stock_max, pr.stock_left + sub.cnt)
    from (select premio_id, count(*) as cnt
            from public.tomb_ganadores
           where codigo = any (select upper(trim(x)) from unnest(p_codigos) as x)
             and premio_id is not null
           group by premio_id) sub
   where sub.premio_id = pr.id and pr.stock_max > 0;
  delete from public.tomb_ganadores
   where codigo = any (select upper(trim(x)) from unnest(p_codigos) as x);
  return jsonb_build_object('ok', true);
end $$;

-- Borrar TODOS + reestablecer todo el stock a su máximo
create or replace function public.tomb_ganadores_clear()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.tomb_admin_guard();
  delete from public.tomb_ganadores where id is not null;
  update public.tomb_premios set stock_left = stock_max where stock_max > 0;
  return jsonb_build_object('ok', true);
end $$;

grant execute on function public.tomb_ganador_del(text)          to authenticated;
grant execute on function public.tomb_ganadores_del_many(text[]) to authenticated;
grant execute on function public.tomb_ganadores_clear()          to authenticated;
