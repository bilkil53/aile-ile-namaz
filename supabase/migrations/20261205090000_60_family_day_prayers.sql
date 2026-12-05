-- Muaf yalnız kişinin kendisine görünür (kullanıcı kararı, 5 Aralık 2026).
-- Aile ekranı günlük kayıtları bu işlevden okur: başkasının Muaf'ı (EXCUSED) boş (NONE) döner.
-- Görünürlük şartları daily_prayers_select politikasıyla (geçiş 44) aynıdır: kendi satırı her zaman;
-- başkasınınki yalnız aynı havuzdaysa, açık rızası varsa ve tarih bugün −2 … +1 aralığındaysa.
-- Bu geçiş yalnız ekler, hiçbir şeyi kısıtlamaz (eski sürümler doğrudan okumaya devam eder).
-- Doğrudan okumanın kendi satırla sınırlanması ayrı geçiştir; ana sürüm yayımlanıp min_build yükselince.
-- Geri alma: drop function if exists public.family_day_prayers(date);
create or replace function public.family_day_prayers(p_date date)
returns table (user_id uuid, prayer_date date, fajr text, dhuhr text, asr text, maghrib text, isha text)
language sql stable security definer set search_path = '' as $$
  select d.user_id, d.prayer_date,
         case when d.user_id = (select auth.uid()) or d.fajr <> 'EXCUSED' then d.fajr else 'NONE' end,
         case when d.user_id = (select auth.uid()) or d.dhuhr <> 'EXCUSED' then d.dhuhr else 'NONE' end,
         case when d.user_id = (select auth.uid()) or d.asr <> 'EXCUSED' then d.asr else 'NONE' end,
         case when d.user_id = (select auth.uid()) or d.maghrib <> 'EXCUSED' then d.maghrib else 'NONE' end,
         case when d.user_id = (select auth.uid()) or d.isha <> 'EXCUSED' then d.isha else 'NONE' end
    from public.daily_prayers d
   where (select auth.uid()) is not null
     and d.prayer_date = p_date
     and (d.user_id = (select auth.uid())
          or (p_date >= ((now() at time zone 'Europe/Istanbul')::date - 2)
              and p_date <= ((now() at time zone 'Europe/Istanbul')::date + 1)
              and private.shares_pool_with(d.user_id)
              and private.has_acik_riza(d.user_id)));
$$;
revoke all on function public.family_day_prayers(date) from public, anon;
grant execute on function public.family_day_prayers(date) to authenticated;
