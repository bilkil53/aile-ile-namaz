-- 56: Hesabın son açtığı uygulama sürümü (yalnız yönetim ekranı için: eski sürümde kalanları görmek).
-- Uygulama her açılışta (girişli, açık rıza sonrası) `report_app_version` çağırır; zamanı sunucu yazar.
-- Sütunlara istemci okuma/yazma izni verilmez: aile üyeleri birbirinin son açılışını göremez (profiles'ta
-- yalnız id, display_name, icon, created_at okunur). Yönetim listesi (yönetim geçişi 57) security definer ile okur.
-- Geçiş numaraları bundan sonra iki klasörde (supabase/migrations, admin/supabase) tek sayaçla ilerler.
alter table public.profiles add column if not exists app_version text;
alter table public.profiles add column if not exists app_seen_at timestamptz;

create or replace function public.report_app_version(p_version text, p_build int) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'yetkisiz' using errcode = '42501'; end if;
  if p_version is null or p_version !~ '^[0-9]{1,4}(\.[0-9]{1,4}){0,3}$' or p_build is null or p_build not between 0 and 999 then
    raise exception 'gecersiz_surum';
  end if;
  update public.profiles set app_version = p_version || ' (' || p_build || ')', app_seen_at = now() where id = auth.uid();
end $$;
revoke all on function public.report_app_version(text, int) from public, anon;
grant execute on function public.report_app_version(text, int) to authenticated;
