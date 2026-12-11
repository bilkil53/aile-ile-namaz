-- 69: Muaf gizliliği ve cinsiyetin korunması (9 Aralık 2026, kullanıcı kararı: "Muaf olduğu süreyi kişi harici
-- kimse göremez"; iki bağımsız inceleme bulguları).
-- 1) family_day_prayers: başkasının Muaf'ı NONE'a çevrildikten sonra beş vakti de boş kalan satırı hiç
--    döndürülmez (satırın varlığı Muaf'ı ele veriyordu). İstemci satırı olmayan üyeyi zaten "—" gösterir.
-- 2) child_week_stars: Muaf hiç sayılmaz ve döndürülmez (excused her zaman 0); tam gün yalnız 5 Kıldı, hedef
--    sabit (istemci). Reis / "Eşi" çocuğun Muaf'ını sayıdan ya da yıldız-tam gün farkından çıkaramaz.
-- 3) transfer_ownership, delete_my_account: ünvan "Aile Reisi" / "Aile Ferdi" ile ezilmeden önce cinsiyeti boş
--    kişinin cinsiyeti cinsiyet belirten ünvandan doldurulur (ör. "Kızı" reis olunca Muaf'ı kapanmasın).
-- İmzalar ve yetkiler değişmez (create or replace). Geri alma: 60, 58, 07/10 ve 09/10'daki tanımlar.

-- Cinsiyet belirten ünvandan cinsiyet (istemcideki femaleTitles / maleTitles ile aynı; "Aile Reisi" belirtmez)
create or replace function private.gender_of_title(p_title text) returns text
language sql immutable set search_path = '' as $$
  select case when p_title in ('Anne','Kızı','Annesi','Ninesi','Gelini') then 'f'
              when p_title in ('Baba','Oğlu','Babası','Dedesi','Damadı') then 'm' end;
$$;
revoke all on function private.gender_of_title(text) from public, anon, authenticated;

create or replace function public.family_day_prayers(p_date date)
returns table(user_id uuid, prayer_date date, fajr text, dhuhr text, asr text, maghrib text, isha text)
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
              and private.has_acik_riza(d.user_id)
              -- gizlendikten sonra boş kalan satır döndürülmez
              and exists (select 1 from unnest(array[d.fajr, d.dhuhr, d.asr, d.maghrib, d.isha]) v
                           where v is not null and v not in ('NONE', 'EXCUSED'))));
$$;

create or replace function public.child_week_stars(p_pool uuid, p_week_start date)
returns table(child_id uuid, stars integer, full_days integer, excused integer, given boolean)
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
           0, -- Muaf gizli: sayılmaz, döndürülmez
           exists (select 1 from private.child_reward_given g
                    where g.pool_id = p_pool and g.child_id = m.user_id and g.week_start = p_week_start)
      from public.pool_members m
      left join lateral (
        select (x.fajr = 'PRAYED')::int + (x.dhuhr = 'PRAYED')::int + (x.asr = 'PRAYED')::int
               + (x.maghrib = 'PRAYED')::int + (x.isha = 'PRAYED')::int as prayed
          from public.daily_prayers x
         where x.user_id = m.user_id and x.prayer_date between p_week_start and p_week_start + 6
      ) d on true
     where m.pool_id = p_pool
       and m.user_id <> (select auth.uid())
       and private.is_child_icon(m.icon)
       and private.has_acik_riza(m.user_id)
     group by m.user_id;
end $$;

create or replace function public.transfer_ownership(p_pool uuid, p_new_owner uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if not exists (select 1 from public.pools where id = p_pool and owner_id = v_uid) then
    raise exception 'not_pool_owner' using errcode = '42501';
  end if;
  if not exists (select 1 from public.pool_members where pool_id = p_pool and user_id = p_new_owner) then
    raise exception 'new_owner_not_member' using errcode = 'P0001';
  end if;
  update public.pools set owner_id = p_new_owner where id = p_pool;
  update public.pool_members set role_title = 'Aile Reisi', icon = '🏡',
         gender = coalesce(gender, private.gender_of_title(role_title))
   where pool_id = p_pool and user_id = p_new_owner;
  update public.pool_members set role_title = 'Aile Ferdi', icon = '👥',
         gender = coalesce(gender, private.gender_of_title(role_title))
   where pool_id = p_pool and user_id = v_uid;
end;
$$;

create or replace function public.delete_my_account()
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  p record;
  v_next uuid;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  for p in select id from public.pools where owner_id = v_uid loop
    select user_id into v_next from public.pool_members
     where pool_id = p.id and user_id <> v_uid order by joined_at limit 1;
    if v_next is null then
      delete from public.pools where id = p.id;
    else
      update public.pools set owner_id = v_next where id = p.id;
      update public.pool_members set role_title = 'Aile Reisi', icon = '🏡',
             gender = coalesce(gender, private.gender_of_title(role_title))
       where pool_id = p.id and user_id = v_next;
    end if;
  end loop;
  delete from auth.users where id = v_uid; -- profil ve tüm kayıtlar zincirleme silinir
end;
$$;
