-- 67: Muaf haftası durumu (8 Aralık 2026, kullanıcı kararı): başlangıç ve bozulma günü kişi başına tek satırda
-- açıkça saklanır; pre_marked: başlangıç gününde hafta başlamadan önce Kıldı / Kılmadı işaretlenmiş vakitler
-- (virgülle; haftayı bozmada sayılmazlar). Önceden başlangıç namaz kayıtlarından tahmin ediliyordu; kayıtlarda işaretin hangi gün
-- konduğu ve elle / otomatik ayrımı olmadığı için geçmiş güne konan işaret haftayı başlatıyor ya da
-- kaydırıyordu. Yalnız kişinin kendisi okur ve yazar (aile göremez: Muaf gizlidir). Silme yetkisi yok;
-- hesap silinince satır profille birlikte silinir. Uygulama tablo yokken de çalışır (hafta telefonda kalır).
-- Geri alma: drop table public.muaf_week;
create table if not exists public.muaf_week (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  start_date date,
  broken_on date,
  pre_marked text,
  updated_at timestamptz not null default now()
);
alter table public.muaf_week enable row level security;
revoke all on public.muaf_week from public, anon, authenticated;
grant select, insert, update on public.muaf_week to authenticated;

drop policy if exists muaf_week_select_own on public.muaf_week;
create policy muaf_week_select_own on public.muaf_week for select to authenticated
  using (user_id = (select auth.uid()));
drop policy if exists muaf_week_insert_own on public.muaf_week;
create policy muaf_week_insert_own on public.muaf_week for insert to authenticated
  with check (user_id = (select auth.uid()));
drop policy if exists muaf_week_update_own on public.muaf_week;
create policy muaf_week_update_own on public.muaf_week for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
