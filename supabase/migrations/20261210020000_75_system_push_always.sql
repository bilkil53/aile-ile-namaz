-- 75: "Seni bekliyor" (GENDER_REQUEST) bildirimi zorunlu (10 Aralık 2026, kullanıcı kararı: birçok akışı etkiliyor).
-- Aile bildirimlerini kapatan kişinin cihaz kaydı artık silinmez; devices.family_alerts = false tutulur.
-- push-family namaz/kaza/dua/katılım bildirimlerini family_alerts kapalı cihaza göndermez, GENDER_REQUEST'i gönderir.
-- request_gender_confirm: sınır yalnız bir cihaza ULAŞMIŞ olaya bağlı (6 saat); ulaşmamışsa 10 dakikada bir yeniden.
-- Geri alma: request_gender_confirm 74'teki tanım; alter table public.devices drop column family_alerts.
alter table public.devices add column if not exists family_alerts boolean not null default true;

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
  if exists (select 1 from public.pool_events e where e.sender_id = v_uid and e.event_type = 'GENDER_REQUEST'
               and (e.created_at > now() - interval '10 minutes'
                    or (e.created_at > now() - interval '6 hours'
                        and exists (select 1 from private.push_deliveries d where d.event_id = e.id)))) then
    return;
  end if;
  insert into public.pool_events (pool_id, sender_id, event_type, target_id)
  values (v_pool, v_uid, 'GENDER_REQUEST', v_owner);
end $$;
revoke all on function public.request_gender_confirm() from public, anon;
grant execute on function public.request_gender_confirm() to authenticated;
