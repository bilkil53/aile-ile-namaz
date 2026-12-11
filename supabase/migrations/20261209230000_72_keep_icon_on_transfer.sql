-- 72: Reislik devrinde ve reis hesabını silince simge korunur (9 Aralık 2026, kullanıcı kararı: nötr simgeler
-- kaldırıldı; simge cinsiyetin ikinci teyidi). 69'da yeni reise 🏡, eski reise 👥 yazılıyordu: her devirden sonra
-- iki kişinin teyidi bozuluyordu. Artık yalnız ünvan değişir ("Aile Reisi" / "Aile Ferdi"); simge ve cinsiyet
-- (boşsa cinsiyet belirten ünvandan, 69 gibi) kalır. İmzalar ve yetkiler değişmez. Geri alma: 69'daki tanımlar.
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
  update public.pool_members set role_title = 'Aile Reisi',
         gender = coalesce(gender, private.gender_of_title(role_title))
   where pool_id = p_pool and user_id = p_new_owner;
  update public.pool_members set role_title = 'Aile Ferdi',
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
      update public.pool_members set role_title = 'Aile Reisi',
             gender = coalesce(gender, private.gender_of_title(role_title))
       where pool_id = p.id and user_id = v_next;
    end if;
  end loop;
  delete from auth.users where id = v_uid; -- profil ve tüm kayıtlar zincirleme silinir
end;
$$;
