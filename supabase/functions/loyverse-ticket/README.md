# loyverse-ticket — Edge Function

Da jugadas de la tómbola a partir del total REAL de un ticket de Loyverse.
El token de Loyverse vive aquí (secreto del servidor), nunca en la página pública.

## Pasos para desplegar (una vez)

1. **Corre el SQL** `tombola-loyverse.sql` en Supabase → SQL Editor → Run.

2. **Consigue tu token de Loyverse**: Loyverse Back Office → Ajustes → Access tokens
   (Integraciones → Tokens de acceso) → crea uno con permiso de LECTURA de recibos (receipts).

3. **Crea la función en Supabase** → Edge Functions → Deploy a new function:
   - Nombre EXACTO: `loyverse-ticket`
   - Pega el contenido de `index.ts`.
   - Deploy.

4. **Guarda el token como secreto**: en Edge Functions → Secrets (o Manage secrets),
   agrega:  `LOYVERSE_TOKEN = <tu token de Loyverse>`
   (SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY los pone Supabase solo; no los toques.)

5. Listo. La pantalla de juego (v16) ya llama a esta función.

## Prueba rápida
- En la tómbola, escribe un número de ticket real de Loyverse + tu nombre + celular → "Obtener mis jugadas".
- El mismo ticket no da jugadas dos veces.
