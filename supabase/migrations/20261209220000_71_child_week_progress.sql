-- 71: Çocuk kartı hedefi "işaretli vakitlerin en az %60'ı Kıldı, en az 2 gün işaret" (9 Aralık 2026, kullanıcı kararı).
-- Sabit 21 yıldız hedefi Muaf'lı haftada kız çocuğu için imkânsızdı. Muaf ebeveyne gösterilmediği için Muaf vakit
-- işaretsiz vakit gibi hiç sayılmaz (Muaf ile boş vakit ayırt edilemez; kural her çocuğa aynı işler).
-- Yeni işlev child_week_progress: child_week_stars ile aynı yetki ve kapsam (yalnız ebeveyn, 🌱 simgeli, açık rızalı
-- çocuk), ek olarak prayed (Kıldı vakit), marked (Kıldı + Kılmadı vakit), marked_days (en az bir Kıldı/Kılmadı olan gün).
-- child_week_stars değişmez (eski sürümler okur). Geri alma: drop function public.child_week_progress(uuid, date).
create or replace function public.child_week_progress(p_pool uuid, p_week_start date)
returns table(child_id uuid, stars integer, full_days integer, prayed integer, marked integer, marked_days integer, given boolean)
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
           coalesce(sum(d.prayed + case when d.prayed = 5 then 1 else 0 end), 0)::int,
           coalesce(sum(case when d.prayed = 5 then 1 else 0 end), 0)::int,
           coalesce(sum(d.prayed), 0)::int,
           coalesce(sum(d.prayed + d.missed), 0)::int,
           coalesce(sum(case when d.prayed + d.missed > 0 then 1 else 0 end), 0)::int,
           exists (select 1 from private.child_reward_given g
                    where g.pool_id = p_pool and g.child_id = m.user_id and g.week_start = p_week_start)
      from public.pool_members m
      left join lateral (
        select (x.fajr = 'PRAYED')::int + (x.dhuhr = 'PRAYED')::int + (x.asr = 'PRAYED')::int
               + (x.maghrib = 'PRAYED')::int + (x.isha = 'PRAYED')::int as prayed,
               (x.fajr = 'MISSED')::int + (x.dhuhr = 'MISSED')::int + (x.asr = 'MISSED')::int
               + (x.maghrib = 'MISSED')::int + (x.isha = 'MISSED')::int as missed
          from public.daily_prayers x
         where x.user_id = m.user_id and x.prayer_date between p_week_start and p_week_start + 6
      ) d on true
     where m.pool_id = p_pool
       and m.user_id <> (select auth.uid())
       and private.is_child_icon(m.icon)
       and private.has_acik_riza(m.user_id)
     group by m.user_id;
end $$;
revoke all on function public.child_week_progress(uuid, date) from public, anon;
grant execute on function public.child_week_progress(uuid, date) to authenticated;
