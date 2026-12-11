-- 70: Erkek kayıtlı kişinin yalnız YENİ Muaf'ı engellenir; önceden kayıtlı Muaf'lar kalır (9 Aralık 2026, kullanıcı
-- kararı: "geçmiş Muaf kayıtları silinmesin"). 68'de tetikleyici satırdaki her EXCUSED'ı NONE yapıyordu: cinsiyeti
-- sonradan erkeğe çevrilen kişi son 2 gündeki eski Muaf'lı günün başka bir vaktini işaretleyince eski Muaf'lar da
-- siliniyordu. Artık UPDATE'te yalnız eski değeri EXCUSED olmayıp EXCUSED'a çevrilen vakit NONE yapılır; INSERT aynı.
-- Uygulama her işaretlemede yalnız tek vakti gönderir (upsert), bu yüzden başka vakitlere dokunulmaz.
-- Bilinen sınır: upsert'in INSERT aşaması eski satırı görmez; erkek kayıtlıdan zaten Muaf olan vakte yeniden gelen
-- EXCUSED (yanıtı kaybolmuş gönderimin tekrarı) o vakti yine NONE yapar.
-- Koşul (havuzda 1'den fazla kişi, gender = 'm' ya da cinsiyet boşken erkek ünvanı) 68 ile aynı; tetikleyici ve
-- yetkiler (29, 31) aynı kalır. Geri alma: 68'deki tanım.
create or replace function private.block_male_excused() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.pool_members m
              where m.user_id = new.user_id
                and (m.gender = 'm' or (m.gender is null and m.role_title in ('Baba','Oğlu','Babası','Dedesi','Damadı')))
                and exists (select 1 from public.pool_members o where o.pool_id = m.pool_id and o.user_id <> m.user_id)) then
    if tg_op = 'INSERT' then
      if new.fajr = 'EXCUSED' then new.fajr := 'NONE'; end if;
      if new.dhuhr = 'EXCUSED' then new.dhuhr := 'NONE'; end if;
      if new.asr = 'EXCUSED' then new.asr := 'NONE'; end if;
      if new.maghrib = 'EXCUSED' then new.maghrib := 'NONE'; end if;
      if new.isha = 'EXCUSED' then new.isha := 'NONE'; end if;
    else
      if new.fajr = 'EXCUSED' and old.fajr is distinct from 'EXCUSED' then new.fajr := 'NONE'; end if;
      if new.dhuhr = 'EXCUSED' and old.dhuhr is distinct from 'EXCUSED' then new.dhuhr := 'NONE'; end if;
      if new.asr = 'EXCUSED' and old.asr is distinct from 'EXCUSED' then new.asr := 'NONE'; end if;
      if new.maghrib = 'EXCUSED' and old.maghrib is distinct from 'EXCUSED' then new.maghrib := 'NONE'; end if;
      if new.isha = 'EXCUSED' and old.isha is distinct from 'EXCUSED' then new.isha := 'NONE'; end if;
    end if;
  end if;
  return new;
end $$;
revoke all on function private.block_male_excused() from public, anon, authenticated;
