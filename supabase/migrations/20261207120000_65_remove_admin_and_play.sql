-- 65: Yönetim uygulaması ve eski Play satın alma yapısı sunucudan kaldırılır (kullanıcı kararı, 7 Aralık 2026).
-- Demo ve gerçek sunucuya 7 Aralık 2026da uygulandı (önce geri alınan deneme, ikisinde 10/10 OK; gerçekte Play kaydı 0 satırdı).
-- Elle lisans RevenueCat panelinden verilecek; hata raporları Supabase panelinden okunur; satın alma RevenueCat ile.
--
-- SİLER (geri alınamaz):
--   işlevler: admin_list_licenses, admin_set_license, admin_revoke_license, admin_app_latest, admin_app_version,
--             admin_list_crash_reports, private.is_admin, apply_play_purchase, revoke_play_purchase,
--             private.play_refresh_pro, private.play_entitled
--   tablolar: private.admins (yönetici listesi), private.admin_app_release (yönetim sürüm kaydı),
--             private.play_purchases (7 Aralık 2026'da iki sunucuda 0 satır)
--   sütun:    public.profiles.pro_seats (geçiş 64; hiç dolmadı)
-- DOKUNMAZ: public.crash_reports ve yazma yolu, report_app_version (56), profiles.pro_paid_until / pro_plan /
--   pro_renewal_notified_until, private.pro_status. Verilmiş elle lisanslar (pro_paid_until) yerinde kalır.
-- Geri alma kaynağı (depo geçmişi): yönetim geçişleri 51–57 ve 64 `admin/supabase/` (son commit dfb9083),
--   50a `supabase/migrations/20261117120000_50a_license_admin.sql`,
--   Play geçişi 51 `supabase/migrations/20261128120000_51_play_purchases.sql` (bu geçişle birlikte main'e alındı; kurulu işlevlerle birebir aynı).
-- Demoda yönetim geçişleri 51–57 hiç uygulanmadı: her satır `if exists`.

drop function if exists public.admin_list_licenses();
drop function if exists public.admin_set_license(uuid, text, text, int);
drop function if exists public.admin_revoke_license(uuid);
drop function if exists public.admin_app_latest();
drop function if exists public.admin_app_version();
drop function if exists public.admin_list_crash_reports(int);
drop function if exists private.is_admin();
drop table if exists private.admins;
drop table if exists private.admin_app_release;

drop function if exists public.apply_play_purchase(uuid, text, text, text, text, timestamptz, text);
drop function if exists public.revoke_play_purchase(text, text);
drop function if exists private.play_refresh_pro(uuid, text, timestamptz);
drop function if exists private.play_entitled(text);
drop table if exists private.play_purchases;

alter table public.profiles drop column if exists pro_seats;
