-- 87: Açık Rıza Metni 4. sürüm (13 Aralık 2026, kullanıcı kararı): cinsiyet hesaba kaydedilir, aileye katılımda
-- aile reisine gösterilir ve "Muaf" seçeneğini yalnız kadın kullanıcılara açmak için kullanılır (geçiş 80-86).
-- Uygulamada Kvkk.rizaTextVersion = 4 ile birlikte.
-- Etki: 3. sürüme verilmiş rızalar geçersiz sayılır: 4. sürüm uygulama rızayı bir kez yeniden sorar;
-- eski sürüm uygulama "uygulamayı güncelleyin" der. Rızası güncel olmayan aileye gösterilmez (44).
-- SIRA: gerçek veritabanında yalnız 4. sürümlü ana sürüm yayımlandıktan ve gizlilik sayfasındaki Açık Rıza
-- Metni güncellendikten sonra uygulanır; önce uygulanırsa eski sürümler güncellenecek sürüm yokken kilitlenir.
-- Geri alma: aynı işlevi "select 3" ile yeniden oluşturmak (verilen 4. sürüm rızalar geçerli kalır).
create or replace function private.riza_version() returns int language sql immutable set search_path = '' as $$ select 4 $$;
revoke all on function private.riza_version() from public, anon, authenticated;
