-- 80-86 birleşik (gerçek veritabanı; 13 Aralık 2026, kullanıcı kararı: tek paket). Demodaki 80-86'nın SON hâli;
-- ara adımlar (84'teki kilit işlevi, 81'deki erkekte Muaf silme tetikleyicileri, 85 gece doldurma) kurulmaz.
-- - Cinsiyet sunucuda: profiles.gender, gender_set_at (80), gender_reis_at (86); my_gender (80), set_my_gender (86).
--   Sütunlara tablo izni verilmez; yalnız kişinin kendisi işlevlerle okur/yazar.
-- - Muaf yalnız kadın kayıtlıya: in_family (81), excuse_allowed (84), is_male (82), block_male_excused (83).
-- - Kilit ve reis onayı: profiles_gender_lock (86) + gender_confirm_guard (86); join_request_gender (83) ve
--   join_request_gender_info (86).
-- - Gece Muaf doldurma kaldırılır (86): iş unschedule, işlev drop.
-- - Geriye dönük doldurma YOK (kullanıcı kararı): kimsenin profiles.gender'ı doldurulmaz; bugünkü reis onayları
--   sıfırlanır, reis üyelerini yeniden onaylar (onay cinsiyeti kilitler).
-- Geri alma (68-79 hâline): 70/73/79'daki block_male_excused, gender_confirm_guard, muaf_week_fill tanımlarını ve
--   78'deki cron.schedule('aile-muaf-week-fill', ...) satırını yeniden çalıştır; drop trigger profiles_gender_lock;
--   drop function private.profiles_gender_lock(), public.my_gender(), public.set_my_gender(text),
--   public.join_request_gender(uuid), public.join_request_gender_info(uuid), private.excuse_allowed(uuid),
--   private.is_male(uuid), private.in_family(uuid); alter table public.profiles drop column gender,
--   drop column gender_set_at, drop column gender_reis_at. Sıfırlanan onaylar geri gelmez (reis yeniden onaylar).

alter table public.profiles add column if not exists gender text check (gender in ('f', 'm'));
alter table public.profiles add column if not exists gender_set_at timestamptz;
alter table public.profiles add column if not exists gender_reis_at timestamptz;

-- 80
create or replace function public.my_gender() returns text
language sql stable security definer set search_path = '' as $$
  select pr.gender from public.profiles pr where pr.id = (select auth.uid())
$$;
revoke all on function public.my_gender() from public, anon;
grant execute on function public.my_gender() to authenticated;

-- 81
create or replace function private.in_family(p_uid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.pool_members m
                  where m.user_id = p_uid
                    and exists (select 1 from public.pool_members o where o.pool_id = m.pool_id and o.user_id <> m.user_id))
$$;

-- 84
create or replace function private.excuse_allowed(p_uid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select case when private.in_family(p_uid)
    then exists (select 1 from public.pool_members m
                  where m.user_id = p_uid and m.gender = 'f' and m.gender_confirmed_at is not null)
    else coalesce((select pr.gender = 'f' from public.profiles pr where pr.id = p_uid), false)
  end
$$;

-- 82
create or replace function private.is_male(p_uid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select pr.gender = 'm' from public.profiles pr where pr.id = p_uid), false)
$$;

revoke all on function private.in_family(uuid), private.excuse_allowed(uuid), private.is_male(uuid)
  from public, anon, authenticated;

-- 83
create or replace function public.join_request_gender(p_request uuid) returns text
language sql stable security definer set search_path = '' as $$
  select pr.gender
    from public.join_requests r
    join public.pools pl on pl.id = r.pool_id and pl.owner_id = (select auth.uid())
    join public.profiles pr on pr.id = r.user_id
   where r.id = p_request and r.status = 'pending'
$$;
revoke all on function public.join_request_gender(uuid) from public, anon;
grant execute on function public.join_request_gender(uuid) to authenticated;

create or replace function private.block_male_excused()
 returns trigger language plpgsql security definer set search_path to '' as $function$
begin
  if not private.excuse_allowed(new.user_id) then
    -- Kadın kayıtlı değil (erkek, boş): yalnız yeni Muaf engellenir, eski kayıtlara dokunulmaz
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
end $function$;

-- 86
create or replace function private.profiles_gender_lock() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if old.gender is not null and new.gender is distinct from old.gender
     and not (session_user <> 'authenticator' and coalesce(current_setting('app.gender_admin', true), '') = '1')
     and not (coalesce(current_setting('app.gender_reis_fix', true), '') = '1' and old.gender_reis_at is null) then
    new.gender := old.gender;
    new.gender_set_at := old.gender_set_at;
  end if;
  if new.gender_reis_at is distinct from old.gender_reis_at
     and coalesce(current_setting('app.gender_reis_fix', true), '') <> '1'
     and not (session_user <> 'authenticator' and coalesce(current_setting('app.gender_admin', true), '') = '1') then
    new.gender_reis_at := old.gender_reis_at;
  end if;
  return new;
end $$;
revoke all on function private.profiles_gender_lock() from public, anon, authenticated;
drop trigger if exists profiles_gender_lock on public.profiles;
create trigger profiles_gender_lock before update of gender, gender_reis_at on public.profiles
  for each row execute function private.profiles_gender_lock();

create or replace function public.set_my_gender(p_gender text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  cur text;
begin
  if (select auth.uid()) is null then raise exception 'not_authenticated' using errcode = '42501'; end if;
  if p_gender is null or p_gender not in ('f', 'm') then raise exception 'invalid_gender' using errcode = '22023'; end if;
  select gender into cur from public.profiles where id = (select auth.uid()) for update;
  if cur is not null then
    if cur = p_gender then return; end if;
    raise exception 'gender_locked' using errcode = 'P0001'; -- değişiklik yalnız destek e-postasıyla
  end if;
  update public.profiles set gender = p_gender, gender_set_at = now() where id = (select auth.uid());
  update public.pool_members set gender = p_gender where user_id = (select auth.uid()) and gender is distinct from p_gender;
end $$;
revoke all on function public.set_my_gender(text) from public, anon;
grant execute on function public.set_my_gender(text) to authenticated;

create or replace function private.gender_confirm_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  pg text;
  reis_at timestamptz;
begin
  select pr.gender, pr.gender_reis_at into pg, reis_at from public.profiles pr where pr.id = new.user_id;
  if coalesce(current_setting('app.gender_confirm', true), '') = '1' and new.gender in ('f', 'm') then
    -- Reis teyidi: ilk onayda (reis_at boş) başkasının cinsiyetini bir kez düzeltebilir; sonra kilitli
    if new.user_id = (select auth.uid()) then
      -- Reis kendini onaylıyor: kilitli cinsiyetini değiştiremez; boşsa ilk seçimi yazılır. Bir kezlik düzeltme
      -- hakkı (gender_reis_at) yalnız başka bir reisin onayıyla kullanılır
      if pg is null then
        update public.profiles set gender = new.gender, gender_set_at = now() where id = new.user_id;
        pg := new.gender;
      end if;
    elsif reis_at is null then
      perform set_config('app.gender_reis_fix', '1', true);
      update public.profiles set gender = new.gender,
             gender_set_at = case when pg is distinct from new.gender then now() else gender_set_at end,
             gender_reis_at = now()
       where id = new.user_id;
      perform set_config('app.gender_reis_fix', '', true);
      pg := new.gender;
    end if;
    new.gender := coalesce(pg, new.gender);
    new.gender_confirmed_at := now();
    return new;
  end if;
  -- Teyitsiz yollar (eski sürüm, ünvan/simge): kilitli cinsiyet korunur
  if pg is not null then new.gender := pg; end if;
  if tg_op = 'INSERT' then
    new.gender_confirmed_at := null;
  elsif new.gender is distinct from old.gender then
    new.gender_confirmed_at := null;
  elsif new.icon is distinct from old.icon and reis_at is null then
    new.gender_confirmed_at := null;
  else
    new.gender_confirmed_at := old.gender_confirmed_at; -- doğrudan yazılamaz
  end if;
  return new;
end $$;
revoke all on function private.gender_confirm_guard() from public, anon, authenticated;

-- Katılım isteği: kişinin seçtiği cinsiyet ve reis onaylı (kilitli, düzeltilemez) olup olmadığı (yalnız havuz sahibi)
create or replace function public.join_request_gender_info(p_request uuid)
returns table(gender text, reis_locked boolean)
language sql stable security definer set search_path = '' as $$
  select pr.gender, pr.gender_reis_at is not null
    from public.join_requests r
    join public.pools pl on pl.id = r.pool_id and pl.owner_id = (select auth.uid())
    join public.profiles pr on pr.id = r.user_id
   where r.id = p_request and r.status = 'pending'
$$;
revoke all on function public.join_request_gender_info(uuid) from public, anon;
grant execute on function public.join_request_gender_info(uuid) to authenticated;

drop function if exists private.gender_locked(uuid);

-- Gece Muaf doldurma kaldırılır
do $$ begin
  if exists (select 1 from cron.job where jobname = 'aile-muaf-week-fill') then
    perform cron.unschedule('aile-muaf-week-fill');
  end if;
end $$;
drop function if exists private.muaf_week_fill();


-- Reis onayları sıfırlanır (geriye dönük doldurma yok): gender_confirm_guard onayın doğrudan silinmesine izin
-- vermediği için tetikleyici yalnız bu güncelleme sırasında kapatılır (aynı işlemde).
alter table public.pool_members disable trigger pool_members_gender_confirm;
update public.pool_members set gender_confirmed_at = null where gender_confirmed_at is not null;
alter table public.pool_members enable trigger pool_members_gender_confirm;
