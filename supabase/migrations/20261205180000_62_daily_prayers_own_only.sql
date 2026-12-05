-- 62: Muaf C (5 Aralık 2026): namaz kayıtları tablosu doğrudan yalnız kişinin kendisine okunur.
-- Aile ekranı günlük kayıtları family_day_prayers işlevinden okur (60; başkasının Muaf'ı NONE döner).
-- Önceki politika aynı havuzdaki rızalı üyenin bugün −2 … +1 satırını HAM okutuyordu (EXCUSED dahil;
-- uygulama gizliyordu ama veri telefona geliyordu, Realtime da ham satırı aileye iletiyordu).
-- Etki: Realtime artık yalnız kendi satırını iletir; aile ekranı başkasının değişikliğini canlı görmez,
-- açılışta/yenilemede family_day_prayers ile günceldir.
-- SIRA: gerçek veritabanında yalnız family_day_prayers kullanan sürüm (v1.28+) zorunluyken (min_build ≥ 29).
-- Geri alma (önceki politika, 44):
--   drop policy if exists daily_prayers_select on public.daily_prayers;
--   create policy daily_prayers_select on public.daily_prayers for select to authenticated using (
--     user_id = (select auth.uid())
--     or (prayer_date >= ((now() at time zone 'Europe/Istanbul')::date - 2)
--         and prayer_date <= ((now() at time zone 'Europe/Istanbul')::date + 1)
--         and private.shares_pool_with(user_id) and private.has_acik_riza(user_id)));
drop policy if exists daily_prayers_select on public.daily_prayers;
create policy daily_prayers_select on public.daily_prayers for select to authenticated
  using (user_id = (select auth.uid()));
