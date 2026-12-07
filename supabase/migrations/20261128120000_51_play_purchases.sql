-- Gerçek sunucuya ve demo sunucuya 1 Aralık 2026da uygulandı (adı 51_play_purchases; önce geri alınan tam deneme OK). Artık değiştirilmez: düzeltme yeni geçişle.
-- 51: Google Play abonelik satın alımları. Yalnız `verify-purchase` ve `play-notify` işlevleri (service_role) yazar.
-- Her satın alma belirtecinin (purchaseToken) tek satırı var: aynı belirteç iki hesaba bağlanamaz.
-- Pro bitişi `profiles.pro_paid_until` alanına yazılır; `private.pro_status` / `my_pro_status` değişmez.

create table if not exists private.play_purchases (
  purchase_token text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  product_id text not null,
  plan text not null check (plan in ('3_ay', '12_ay')),
  state text not null,
  expiry timestamptz not null,
  order_id text,
  updated_at timestamptz not null default now()
);
create index if not exists play_purchases_user_idx on private.play_purchases(user_id);
alter table private.play_purchases enable row level security;
revoke all on private.play_purchases from public, anon, authenticated;

-- Hakkı süren abonelik durumları (iptal edilmiş ama dönemi bitmemiş olan da dahil). REVOKED = iade edildi (bizim değerimiz).
create or replace function private.play_entitled(p_state text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p_state in ('SUBSCRIPTION_STATE_ACTIVE', 'SUBSCRIPTION_STATE_CANCELED', 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD'), false);
$$;
revoke all on function private.play_entitled(text) from public, anon, authenticated;

-- Pro bitişini kullanıcının satın almalarından yeniden hesaplar.
-- Uzatma: hakkı süren en geç bitiş daha ilerideyse yazılır.
-- Düşürme (p_lost = hakkı düşen satın almanın eski bitişi): Pro'yu o satın alma sağlıyorduysa kalan geçerli satın almaya
-- indirilir, yoksa kaldırılır. Daha geç biten başka bir lisans (ör. elle verilmiş) korunur.
create or replace function private.play_refresh_pro(p_uid uuid, p_plan text, p_lost timestamptz) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare v_max timestamptz; v_cur timestamptz;
begin
  select max(expiry) into v_max from private.play_purchases
   where user_id = p_uid and expiry > now() and private.play_entitled(state);
  select pro_paid_until into v_cur from public.profiles where id = p_uid;
  if v_max is not null and v_max > coalesce(v_cur, '-infinity') then
    update public.profiles set pro_paid_until = v_max, pro_plan = coalesce(p_plan, pro_plan) where id = p_uid;
    return v_max;
  end if;
  if p_lost is not null and v_cur > now() and v_cur <= p_lost then
    update public.profiles
       set pro_paid_until = v_max,
           pro_plan = case when v_max is null then null else pro_plan end,
           pro_renewal_notified_until = case when v_max is null then null else pro_renewal_notified_until end
     where id = p_uid;
    return v_max;
  end if;
  return v_cur;
end $$;
revoke all on function private.play_refresh_pro(uuid, text, timestamptz) from public, anon, authenticated;

-- Google'daki güncel durumu kaydeder ve Pro bitişini günceller. İki yerden çağrılır: `verify-purchase` (uygulama
-- satın alınca/açılınca) ve `play-notify` (Google anlık bildirimi: yenileme, iptal, askı, geri alma).
-- Havuzda reis olmayan üye satın alamaz (kural B). Belirteç başka hesaba bağlıysa reddedilir.
-- İade edilmiş (REVOKED) satın alma aynı siparişle yeniden hak vermez; yalnız yeni bir ödeme (yeni sipariş) açar.
create or replace function public.apply_play_purchase(
  p_uid uuid, p_token text, p_product text, p_plan text, p_state text, p_expiry timestamptz, p_order text)
returns timestamptz language plpgsql security definer set search_path = '' as $$
declare v_owner uuid; v_old_state text; v_old_exp timestamptz; v_old_order text; v_lost timestamptz;
  v_grant boolean := private.play_entitled(p_state) and p_expiry > now();
begin
  if p_plan not in ('3_ay', '12_ay') then raise exception 'gecersiz_plan'; end if;
  select user_id, state, expiry, order_id into v_owner, v_old_state, v_old_exp, v_old_order
    from private.play_purchases where purchase_token = p_token for update;
  if v_owner is not null and v_owner <> p_uid then raise exception 'token_other_user'; end if;
  if v_old_state = 'REVOKED' and coalesce(p_order, '') = coalesce(v_old_order, '') then
    if v_grant then raise exception 'revoked'; end if;
    return (select pro_paid_until from public.profiles where id = p_uid);
  end if;
  if v_grant and exists (select 1 from public.pool_members m join public.pools p on p.id = m.pool_id
                          where m.user_id = p_uid and p.owner_id <> p_uid) then
    raise exception 'not_reis';
  end if;
  insert into private.play_purchases (purchase_token, user_id, product_id, plan, state, expiry, order_id)
  values (p_token, p_uid, p_product, p_plan, p_state, p_expiry, p_order)
  on conflict (purchase_token) do update
    set product_id = excluded.product_id, plan = excluded.plan, state = excluded.state,
        expiry = excluded.expiry, order_id = excluded.order_id, updated_at = now();
  -- Bu belirtecin hakkı düştü ya da kısaldı mı (askı, geri alma, süre bitimi)?
  if private.play_entitled(v_old_state) and (not v_grant or p_expiry < v_old_exp) then v_lost := v_old_exp; end if;
  return private.play_refresh_pro(p_uid, case when v_grant then p_plan end, v_lost);
end $$;
revoke all on function public.apply_play_purchase(uuid, text, text, text, text, timestamptz, text) from public, anon, authenticated;
grant execute on function public.apply_play_purchase(uuid, text, text, text, text, timestamptz, text) to service_role;

-- İade (Google voided bildirimi, `play-notify` Google listesinde doğruladıktan sonra): satın alma REVOKED olur,
-- Pro hemen yeniden hesaplanır. Bilinmeyen belirteçte bir şey yapmaz (null döner).
create or replace function public.revoke_play_purchase(p_token text, p_order text) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid; v_state text; v_exp timestamptz;
begin
  select user_id, state, expiry into v_uid, v_state, v_exp
    from private.play_purchases where purchase_token = p_token for update;
  if v_uid is null then return null; end if;
  update private.play_purchases
     set state = 'REVOKED', order_id = coalesce(nullif(p_order, ''), order_id), updated_at = now()
   where purchase_token = p_token;
  return private.play_refresh_pro(v_uid, null, case when private.play_entitled(v_state) then v_exp end);
end $$;
revoke all on function public.revoke_play_purchase(text, text) from public, anon, authenticated;
grant execute on function public.revoke_play_purchase(text, text) to service_role;
