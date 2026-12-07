-- 66: Kullanılmayan Pro planı sütunu ve sürüm / son açılış kaydı kaldırılır (kullanıcı kararı, 7 Aralık 2026:
-- kullanılmayan satır bırakılmaz).
-- Demo ve gerçek sunucuya 7 Aralık 2026da uygulandı (önce geri alınan deneme, ikisinde 10/10 OK).
--
-- profiles.pro_plan: yalnız yönetim uygulaması ve eski Play işlevleri yazıp okuyordu (50a, 51); ikisi de 65 ile
--   kalktı. 7 Aralık 2026'da iki sunucuda hiçbir satırda dolu değildi; başvuran işlev, politika ya da kod yok.
-- Sürüm kaydı (56): report_app_version işlevi ile profiles.app_version / app_seen_at sütunları. Tek okuyanı yönetim
--   uygulamasıydı; aynı bilgiyi (son görülen sürüm ve zaman) RevenueCat tutacak. Yayındaki uygulamalar işlevi her
--   açılışta çağırır; hata sessizce geçilir (lib/data.dart), işlev kalkınca kullanıcı bir şey görmez.
--   SİLER: gerçek sunucuda dolu sürüm / son açılış değerleri (7 Aralık 2026'da 10 hesap); geri alınamaz.
-- DOKUNMAZ: crash_reports.app_version (hata raporunun sürümü), pro_paid_until, pro_until,
--   pro_renewal_notified_until, private.pro_status.
-- Geri alma kaynağı: `supabase/migrations/20261117120000_50a_license_admin.sql` (pro_plan),
--   `supabase/migrations/20261201120000_56_app_version.sql` (sürüm kaydı).

alter table public.profiles drop column if exists pro_plan;

drop function if exists public.report_app_version(text, int);
alter table public.profiles drop column if exists app_version;
alter table public.profiles drop column if exists app_seen_at;
