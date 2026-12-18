-- ============================================================
--  MOZZAFIATO · Tómbola — Fase 5: página de premio por QR (para el cel)
--  Correr UNA vez en Supabase → SQL Editor → Run (después de las anteriores).
--  Aditivo. Permite que el comensal escanee un QR en el iPad y abra su
--  felicitación en su propio celular para compartir.
-- ============================================================

-- Consulta pública de un premio por su código (para la página de felicitación
-- en el cel). Devuelve solo el nombre del premio y su emoji; es el código del
-- propio ganador, no expone datos sensibles.
create or replace function public.tomb_premio_consulta(p_codigo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g public.tomb_ganadores;
begin
  select * into g from public.tomb_ganadores where codigo = upper(trim(p_codigo));
  if g is null then return jsonb_build_object('error','NO_EXISTE'); end if;
  return jsonb_build_object('codigo', g.codigo, 'premio', g.premio_nombre, 'emoji', g.emoji, 'entregado', g.entregado);
end $$;

grant execute on function public.tomb_premio_consulta(text) to anon, authenticated;

-- Listo.
