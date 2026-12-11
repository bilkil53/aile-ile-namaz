-- 77: Açık Rıza Metni 3. sürüm (11 Aralık 2026, kullanıcı kararı): 15 yaş altı çocukta ebeveyn artık
-- haftalık Muaf sayısını görmez; işaretlenen vakitlerin kılınma oranını (kılınan, işaretlenen vakit ve
-- işaretli gün sayısı) görür (geçiş 69, 71). Uygulamada Kvkk.rizaTextVersion = 3 ile birlikte.
-- Etki: 2. sürüme verilmiş rızalar geçersiz sayılır: 3. sürüm uygulama rızayı bir kez yeniden sorar;
-- eski sürüm uygulama "uygulamayı güncelleyin" der. Rızası güncel olmayan aileye gösterilmez (44).
-- SIRA: gerçek veritabanında yalnız 3. sürümlü ana sürüm yayımlandıktan sonra uygulanır;
-- önce uygulanırsa eski sürümler güncellenecek sürüm yokken kilitlenir.
-- Geri alma: aynı işlevi "select 2" ile yeniden oluşturmak (verilen 3. sürüm rızalar geçerli kalır).
create or replace function private.riza_version() returns int language sql immutable set search_path = '' as $$ select 3 $$;
revoke all on function private.riza_version() from public, anon, authenticated;
