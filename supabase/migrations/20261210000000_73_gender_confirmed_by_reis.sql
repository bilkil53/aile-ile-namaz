-- 73: Ailede cinsiyet ve simge reisin AÇIK teyidiyle geçerli (10 Aralık 2026, kullanıcı kararı). Tutarlı kayıt
-- (ör. "Kızı" + kız simgesi + 'f') teyit sayılmıyordu ama kapı onu da geçiyordu; artık her üye reis tarafından bir
-- kez açıkça teyit edilir, o zamana kadar üye uygulamada bekler (istemci).
-- gender_confirmed_at: yalnız reisin teyit işlevleri yazar (confirm_member_gender, approve_join_confirmed). Cinsiyet
-- ya da simge başka yoldan değişirse (eski sürüm, set_member_role) işaret silinir; yalnız ünvan değişimi (devir)
-- silmez. Mevcut satırlar boş başlar. Eski işlevlerin imzaları ve yetkileri değişmez.
-- Geri alma: drop function public.confirm_member_gender(uuid,uuid,text,text,text),
-- public.approve_join_confirmed(uuid,text,text,text,text,text,text); drop trigger pool_members_gender_confirm;
-- drop function private.gender_confirm_guard(); alter table public.pool_members drop column gender_confirmed_at.
alter table public.pool_members add column if not exists gender_confirmed_at timestamptz;

create or replace function private.gender_confirm_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(current_setting('app.gender_confirm', true), '') = '1' then
    new.gender_confirmed_at := case when new.gender in ('f', 'm') then now() end;
  elsif tg_op = 'INSERT' then
    new.gender_confirmed_at := null;
  elsif new.gender is distinct from old.gender or new.icon is distinct from old.icon then
    new.gender_confirmed_at := null;
  else
    new.gender_confirmed_at := old.gender_confirmed_at; -- doğrudan yazılamaz
  end if;
  return new;
end $$;
revoke all on function private.gender_confirm_guard() from public, anon, authenticated;

drop trigger if exists pool_members_gender_confirm on public.pool_members;
create trigger pool_members_gender_confirm before insert or update on public.pool_members
  for each row execute function private.gender_confirm_guard();

-- Reis bir üyenin (ya da kendi) ünvanını, simgesini ve cinsiyetini açıkça teyit eder (set_member_role ile aynı kurallar).
create or replace function public.confirm_member_gender(p_pool uuid, p_user uuid, p_role text, p_icon text, p_gender text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_gender is null or p_gender not in ('f', 'm') then raise exception 'gecersiz_cinsiyet' using errcode = '22023'; end if;
  perform set_config('app.gender_confirm', '1', true);
  perform public.set_member_role(p_pool, p_user, p_role, p_icon, p_gender);
  perform set_config('app.gender_confirm', '', true);
end $$;
revoke all on function public.confirm_member_gender(uuid, uuid, text, text, text) from public, anon;
grant execute on function public.confirm_member_gender(uuid, uuid, text, text, text) to authenticated;

-- Katılım onayında reisin seçtiği cinsiyet + simge teyit sayılır (approve_join_with_roles ile aynı kurallar).
create or replace function public.approve_join_confirmed(
  p_request uuid, p_member_role text, p_member_icon text,
  p_owner_role text default null, p_owner_icon text default null,
  p_member_gender text default null, p_owner_gender text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform set_config('app.gender_confirm', '1', true);
  perform public.approve_join_with_roles(p_request, p_member_role, p_member_icon, p_owner_role, p_owner_icon,
                                         p_member_gender, p_owner_gender);
  perform set_config('app.gender_confirm', '', true);
end $$;
revoke all on function public.approve_join_confirmed(uuid, text, text, text, text, text, text) from public, anon;
grant execute on function public.approve_join_confirmed(uuid, text, text, text, text, text, text) to authenticated;
