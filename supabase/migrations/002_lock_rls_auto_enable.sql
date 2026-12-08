-- Supabase's auto-RLS helper should not be callable from the app.
revoke execute on function public.rls_auto_enable() from public, anon, authenticated;
