-- 68: Erkeğe Muaf engeli yalnız aile modunda ve yalnız açık erkek kaydında (9 Aralık 2026, kullanıcı kararı).
-- Cinsiyeti ailede reis, bireyselde (havuzu yok ya da havuzda tek kişi; aile dağılınca dahil) kişi kendisi seçer;
-- bireysel beyan yalnız telefondadır, sunucu bilmez. Önceden tetikleyici kişinin herhangi bir havuz kaydına bakıyor
-- ve cinsiyeti boş "Aile Reisi"ni erkek sayıyordu: aile dağılınca tek kalan kadın reisin Muaf'ı sessizce siliniyordu.
-- Artık yalnız 1'den fazla kişili havuzda, gender = 'm' ya da cinsiyet belirten erkek ünvanında (Baba, Oğlu,
-- Babası, Dedesi, Damadı) engellenir; "Aile Reisi" cinsiyet belirtmez. Tetikleyici ve yetkiler (29, 31) aynı kalır.
-- Geri alma: 29'daki tanım (role_title listesine 'Aile Reisi' ve havuz boyutu koşulu yok).
create or replace function private.block_male_excused() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.pool_members m
              where m.user_id = new.user_id
                and (m.gender = 'm' or (m.gender is null and m.role_title in ('Baba','Oğlu','Babası','Dedesi','Damadı')))
                and exists (select 1 from public.pool_members o where o.pool_id = m.pool_id and o.user_id <> m.user_id)) then
    if new.fajr = 'EXCUSED' then new.fajr := 'NONE'; end if;
    if new.dhuhr = 'EXCUSED' then new.dhuhr := 'NONE'; end if;
    if new.asr = 'EXCUSED' then new.asr := 'NONE'; end if;
    if new.maghrib = 'EXCUSED' then new.maghrib := 'NONE'; end if;
    if new.isha = 'EXCUSED' then new.isha := 'NONE'; end if;
  end if;
  return new;
end $$;
revoke all on function private.block_male_excused() from public, anon, authenticated;
