-- 79: Gece Muaf doldurma (78) yalnız açık rızası güncel olanlara yazar (12 Aralık 2026, kullanıcı kararı).
-- Uygulama rızası güncel olmayanın kayıt yazmasını engelliyor; sunucu işi de aynı kurala uyar
-- (acik_riza_at dolu ve acik_riza_version >= private.riza_version()). Başka bir şey değişmez.
-- Geri alma: 78'deki işlev tanımını yeniden çalıştırmak.
create or replace function private.muaf_week_fill() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Europe/Istanbul')::date;
  w record;
  d date;
  cur text[];
  first int;
  fill boolean[];
  n integer := 0;
  i int;
  j int;
begin
  for w in
    select mw.user_id, mw.start_date, mw.broken_on from public.muaf_week mw
     where mw.start_date is not null and mw.start_date < today - 2
       and exists (select 1 from public.profiles pr
                    where pr.id = mw.user_id and pr.acik_riza_at is not null
                      and coalesce(pr.acik_riza_version, 0) >= private.riza_version())
       and not exists (select 1 from public.pool_members m
                        where m.user_id = mw.user_id
                          and (m.gender = 'm' or (m.gender is null and m.role_title in ('Baba','Oğlu','Babası','Dedesi','Damadı')))
                          and exists (select 1 from public.pool_members o where o.pool_id = m.pool_id and o.user_id <> m.user_id))
  loop
    for i in 0..4 loop
      d := w.start_date + i;
      exit when d >= today - 2 or (w.broken_on is not null and d >= w.broken_on);
      select array[x.fajr, x.dhuhr, x.asr, x.maghrib, x.isha] into cur
        from public.daily_prayers x where x.user_id = w.user_id and x.prayer_date = d;
      if cur is null then cur := array['NONE', 'NONE', 'NONE', 'NONE', 'NONE']; end if;
      first := 1;
      if i = 0 then
        for j in 1..5 loop
          if cur[j] = 'EXCUSED' then first := j + 1; exit; end if;
        end loop;
      end if;
      fill := array[false, false, false, false, false];
      for j in first..5 loop
        fill[j] := coalesce(cur[j], 'NONE') = 'NONE';
      end loop;
      continue when not (true = any(fill));
      insert into public.daily_prayers as t (user_id, prayer_date, fajr, dhuhr, asr, maghrib, isha)
      values (w.user_id, d,
              case when fill[1] then 'EXCUSED' else 'NONE' end, case when fill[2] then 'EXCUSED' else 'NONE' end,
              case when fill[3] then 'EXCUSED' else 'NONE' end, case when fill[4] then 'EXCUSED' else 'NONE' end,
              case when fill[5] then 'EXCUSED' else 'NONE' end)
      on conflict (user_id, prayer_date) do update set
        fajr    = case when fill[1] and t.fajr    = 'NONE' then 'EXCUSED' else t.fajr end,
        dhuhr   = case when fill[2] and t.dhuhr   = 'NONE' then 'EXCUSED' else t.dhuhr end,
        asr     = case when fill[3] and t.asr     = 'NONE' then 'EXCUSED' else t.asr end,
        maghrib = case when fill[4] and t.maghrib = 'NONE' then 'EXCUSED' else t.maghrib end,
        isha    = case when fill[5] and t.isha    = 'NONE' then 'EXCUSED' else t.isha end;
      n := n + 1;
    end loop;
  end loop;
  return n;
end $$;
revoke all on function private.muaf_week_fill() from public, anon, authenticated;
