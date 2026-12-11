-- 76: Muaf haftası kaydı en çok 12 gün saklanır (11 Aralık 2026, kullanıcı kararı: hafta bitince 7 gün sonra silinsin;
-- 5 gün hafta + 7 gün). Özel nitelikli veri (KVKK md. 6) gerektiğinden uzun tutulmaz.
-- private.muaf_week_cleanup(): başlangıcı 12 günden eski ya da boş satırları siler; pg_cron her gün 00:41 UTC çalıştırır.
-- Yazma koruması: 12 günden eski başlangıç yazılırsa (eski uygulama telefondaki eski haftayı geri gönderirse) satır
-- boşaltılır; istek hata vermez (eski uygulama sürekli yeniden denemesin), temizlik boş satırı siler.
-- Geri alma: select cron.unschedule('aile-muaf-week-cleanup'); drop trigger muaf_week_retention on public.muaf_week;
-- drop function private.muaf_week_retention(); drop function private.muaf_week_cleanup().
create or replace function private.muaf_week_cleanup() returns integer
language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  delete from public.muaf_week
   where start_date is null or start_date < (now() at time zone 'Europe/Istanbul')::date - 12;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function private.muaf_week_cleanup() from public, anon, authenticated;

create or replace function private.muaf_week_retention() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.start_date is not null and new.start_date < (now() at time zone 'Europe/Istanbul')::date - 12 then
    new.start_date := null;
    new.broken_on := null;
    new.pre_marked := null;
  end if;
  return new;
end $$;
revoke all on function private.muaf_week_retention() from public, anon, authenticated;

drop trigger if exists muaf_week_retention on public.muaf_week;
create trigger muaf_week_retention before insert or update on public.muaf_week
  for each row execute function private.muaf_week_retention();

select cron.unschedule(jobid) from cron.job where jobname = 'aile-muaf-week-cleanup';
select cron.schedule('aile-muaf-week-cleanup', '41 0 * * *', $job$select private.muaf_week_cleanup()$job$);

select private.muaf_week_cleanup();
