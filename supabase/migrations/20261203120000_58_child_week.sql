-- 58: Çocuk haftalık karnesi. Ebeveyn (havuz sahibi reis ve ünvanı "Eşi" olan üye) karnesinde,
-- 15 yaş altı çocukların haftalık YILDIZ TOPLAMINI görür; günlük ayrıntı açılmaz, bildirim yoktur.
-- 15 yaş altı çocuk: reisin seçtiği "15 yaş altı" simgesi (lib/models.dart kidIcons ile aynı).
-- Yıldız (lib/karne_stars.dart ile aynı): kılınan her vakit 1; 5 vaktin hepsi kılındı/muafsa ve en az
-- biri kılındıysa +1. "Hediye verildi" işareti ortaktır: reis işaretlerse eşinde de kalkar.
-- Muaf vakit sayısı da döner: istemci hedefi muaf vakit oranında düşürür (muaf puan kırmaz).
-- Rızası (açık rıza) olmayan çocuk listelenmez (değişiklik 44 ile aynı kural). Yalnız son 2 hafta.

create or replace function private.is_child_icon(p_icon text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p_icon in ('👦🌱', '👧🌱', '🧕🌱'), false);
$$;

create or replace function private.is_pool_parent(p_pool uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.pools p where p.id = p_pool and p.owner_id = (select auth.uid()))
      or exists (select 1 from public.pool_members m
                  where m.pool_id = p_pool and m.user_id = (select auth.uid()) and m.role_title = 'Eşi');
$$;
revoke all on function private.is_child_icon(text) from public, anon, authenticated;
revoke all on function private.is_pool_parent(uuid) from public, anon, authenticated;

-- Hediye verildi işareti: yalnız fonksiyonlarla okunur/yazılır. 3 haftadan eskisi silinir.
create table if not exists private.child_reward_given (
  pool_id uuid not null references public.pools(id) on delete cascade,
  child_id uuid not null references public.profiles(id) on delete cascade,
  week_start date not null,
  given_at timestamptz not null default now(),
  primary key (pool_id, child_id, week_start)
);
alter table private.child_reward_given enable row level security;
revoke all on private.child_reward_given from public, anon, authenticated;

-- Hafta: pazartesi başlar; pazarı gelmiş (TR saatiyle en geç yarın) ve son 2 hafta içinde olmalı
-- (istemci yalnız biten son haftayı ister; aile görünürlüğü dar tutulur).
create or replace function private.valid_child_week(p_week_start date) returns boolean
language sql stable set search_path = '' as $$
  select p_week_start is not null
     and extract(isodow from p_week_start) = 1
     and p_week_start + 6 <= (now() at time zone 'Europe/Istanbul')::date + 1
     and p_week_start >= (now() at time zone 'Europe/Istanbul')::date - 14;
$$;
revoke all on function private.valid_child_week(date) from public, anon, authenticated;

create or replace function public.child_week_stars(p_pool uuid, p_week_start date)
returns table(child_id uuid, stars int, full_days int, excused int, given boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null or not private.is_pool_parent(p_pool) then
    raise exception 'yetki yok' using errcode = '42501';
  end if;
  if not private.valid_child_week(p_week_start) then
    raise exception 'gecersiz hafta' using errcode = '22023';
  end if;
  return query
    select m.user_id,
           coalesce(sum(d.prayed + case when d.ok = 5 and d.prayed > 0 then 1 else 0 end), 0)::int,
           coalesce(sum(case when d.ok = 5 and d.prayed > 0 then 1 else 0 end), 0)::int,
           coalesce(sum(d.ok - d.prayed), 0)::int,
           exists (select 1 from private.child_reward_given g
                    where g.pool_id = p_pool and g.child_id = m.user_id and g.week_start = p_week_start)
      from public.pool_members m
      left join lateral (
        select (x.fajr = 'PRAYED')::int + (x.dhuhr = 'PRAYED')::int + (x.asr = 'PRAYED')::int
               + (x.maghrib = 'PRAYED')::int + (x.isha = 'PRAYED')::int as prayed,
               (x.fajr in ('PRAYED', 'EXCUSED'))::int + (x.dhuhr in ('PRAYED', 'EXCUSED'))::int
               + (x.asr in ('PRAYED', 'EXCUSED'))::int + (x.maghrib in ('PRAYED', 'EXCUSED'))::int
               + (x.isha in ('PRAYED', 'EXCUSED'))::int as ok
          from public.daily_prayers x
         where x.user_id = m.user_id and x.prayer_date between p_week_start and p_week_start + 6
      ) d on true
     where m.pool_id = p_pool
       and m.user_id <> (select auth.uid())
       and private.is_child_icon(m.icon)
       and private.has_acik_riza(m.user_id)
     group by m.user_id;
end $$;
revoke all on function public.child_week_stars(uuid, date) from public, anon;
grant execute on function public.child_week_stars(uuid, date) to authenticated;

create or replace function public.mark_child_reward_given(p_pool uuid, p_child uuid, p_week_start date)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null or not private.is_pool_parent(p_pool) then
    raise exception 'yetki yok' using errcode = '42501';
  end if;
  if not private.valid_child_week(p_week_start)
     or not exists (select 1 from public.pool_members m
                     where m.pool_id = p_pool and m.user_id = p_child and private.is_child_icon(m.icon)) then
    raise exception 'gecersiz istek' using errcode = '22023';
  end if;
  insert into private.child_reward_given(pool_id, child_id, week_start) values (p_pool, p_child, p_week_start)
    on conflict do nothing;
  delete from private.child_reward_given where week_start < (now() at time zone 'Europe/Istanbul')::date - 21;
end $$;
revoke all on function public.mark_child_reward_given(uuid, uuid, date) from public, anon;
grant execute on function public.mark_child_reward_given(uuid, uuid, date) to authenticated;
