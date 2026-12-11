-- 74: Reisin teyidini bekleyen üye reise bildirim gönderir (10 Aralık 2026, kullanıcı kararı). Yeni olay türü
-- GENDER_REQUEST (hedef yalnız reis; push-family metni: "… seni bekliyor", Muaf ya da cinsiyet adı geçmez).
-- request_gender_confirm: yalnız çok kişili havuzda reis olmayan, teyidi (73) olmayan üye; 6 saatte en çok 1.
-- Teyitliyse ya da tek kişiyse sessizce hiçbir şey yapmaz. Geri alma: işlevi sil, kısıtı 37'deki listeye döndür.
alter table public.pool_events drop constraint pool_events_event_type_check;
alter table public.pool_events add constraint pool_events_event_type_check
  check (event_type = any (array['PRAYED','MISSED','KAZA','DUA','MEMBER_JOINED','MEMBER_LEFT','PRO_REQUEST','PRO_DECLINED','ALL_PRAYED','GENDER_REQUEST']));

create or replace function public.request_gender_confirm() returns void
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_pool uuid; v_owner uuid; v_ok timestamptz;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select p.id, p.owner_id, m.gender_confirmed_at into v_pool, v_owner, v_ok
    from public.pool_members m join public.pools p on p.id = m.pool_id
   where m.user_id = v_uid limit 1;
  if v_pool is null or v_owner = v_uid or v_ok is not null then return; end if;
  if not exists (select 1 from public.pool_members o where o.pool_id = v_pool and o.user_id <> v_uid) then return; end if;
  if exists (select 1 from public.pool_events where sender_id = v_uid and event_type = 'GENDER_REQUEST'
               and created_at > now() - interval '6 hours') then
    return;
  end if;
  insert into public.pool_events (pool_id, sender_id, event_type, target_id)
  values (v_pool, v_uid, 'GENDER_REQUEST', v_owner);
end $$;
revoke all on function public.request_gender_confirm() from public, anon;
grant execute on function public.request_gender_confirm() to authenticated;
