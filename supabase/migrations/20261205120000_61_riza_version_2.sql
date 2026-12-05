-- 61: Açık Rıza Metni 2. sürüm (5 Aralık 2026): metne Muaf işareti (sağlık durumunu da ortaya koyabilir),
-- 15 yaş altı çocukta ebeveynin gördüğü haftalık toplam ve Muaf sayısı eklendi; aydınlatma metnine
-- "uygulama sürümü ve son açılış zamanı" eklendi. Uygulamada Kvkk.rizaTextVersion = 2 ile birlikte.
-- Etki: 1. sürüme verilmiş rızalar geçersiz sayılır (my_consent_status 'riza' false): 2. sürüm uygulama
-- rızayı bir kez yeniden sorar; 1. sürüm uygulama "uygulamayı güncelleyin" der.
-- SIRA: gerçek veritabanında yalnız 2. sürümlü ana sürüm (v1.28) yayımlandıktan sonra uygulanır;
-- önce uygulanırsa eski sürümler güncellenecek sürüm yokken kilitlenir.
-- Geri alma: aynı işlevi "select 1" ile yeniden oluşturmak (verilen 2. sürüm rızalar geçerli kalır).
create or replace function private.riza_version() returns int language sql immutable set search_path = '' as $$ select 2 $$;
revoke all on function private.riza_version() from public, anon, authenticated;
