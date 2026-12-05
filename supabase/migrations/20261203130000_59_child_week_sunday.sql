-- 59: Çocuk haftalık karnesi, hafta kuralı sıkılaştırıldı. 58'de hafta, pazarı TR saatiyle "en geç yarın"
-- olunca açılıyordu (cumartesi de); ebeveyn API'yi doğrudan çağırarak yarım haftanın toplamını bir gün erken
-- görebiliyordu. Artık hafta yalnız pazarı (TR) gelince açılır. Uygulama kartı pazar yatsıdan 1 saat sonra ister,
-- bu yüzden uygulamada değişen bir şey yoktur.

create or replace function private.valid_child_week(p_week_start date) returns boolean
language sql stable set search_path = '' as $$
  select p_week_start is not null
     and extract(isodow from p_week_start) = 1
     and p_week_start + 6 <= (now() at time zone 'Europe/Istanbul')::date
     and p_week_start >= (now() at time zone 'Europe/Istanbul')::date - 14;
$$;
revoke all on function private.valid_child_week(date) from public, anon, authenticated;
