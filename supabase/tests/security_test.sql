-- Sunucu güvenlik ve kural testleri (canlı veritabanında, GERİ ALINARAK çalışır).
-- Çalıştırma: Supabase SQL Editor'e yapıştır ya da execute_sql ile çalıştır.
-- Blok her durumda sonunda hata fırlatır: tüm değişiklikler geri alınır, veri kalmaz.
-- CI: GitHub'da SUPABASE_DB_URL gizli ayarı tanımlıysa her derlemede çalışır; "SONUC: OK" yoksa yayın durur.
--   Mesaj "SONUC: OK" ile başlıyorsa tüm testler geçti.
--   "SONUC: HATA" ile başlıyorsa başarısız testler listelenir.
-- Gereken: en az bir havuz üyesi (pool_members). Erkek üye yoksa o test atlanır.
do $$
declare
  u uuid; p uuid; male uuid; fem uuid; o uuid;
  fails text := ''; passed int := 0; skipped text := ''; uyari text := ''; rv int;
  n int; kisitli boolean;
begin
  -- Aile görünürlüğü testleri ikinci bir üye ister: en az iki üyeli bir havuz seçilir (yoksa test başarısız)
  select m.user_id, m.pool_id into u, p from public.pool_members m
   where (select count(*) from public.pool_members m2 where m2.pool_id = m.pool_id) >= 2 limit 1;
  if u is null then raise exception 'SONUC: HATA test icin en az iki uyeli havuz yok (aile gorunurlugu sinanamaz)'; end if;
  -- Olay testleri rızası olan kişiyle yapılır (rızasız kişinin olayları sunucuda düşürülür, değişiklik 44)
  update public.profiles set acik_riza_at = now(), acik_riza_version = private.riza_version() where id = u;
  -- Sunucu Pro kilidi (45) açık olsa da olay testleri etkilenmesin: test kişisine geçici Pro
  update public.profiles set pro_until = now() + interval '1 day' where id = u;

  -- 1) Misafir (anon): Pro, test ve iç fonksiyonlar çağrılamaz
  set local role anon;
  begin perform public.redeem_pro_code('1'); fails := fails || 'anon_pro_kodu_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin perform public.test_restart_trial(); fails := fails || 'anon_test_restart_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin perform public.my_pro_status(); fails := fails || 'anon_my_pro_status_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin perform public.request_pro_from_reis(); fails := fails || 'anon_request_pro_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin perform private.retry_push_events(); fails := fails || 'anon_retry_push_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  -- Bildirim adresi ayarı okunamaz (geçiş 47 henüz uygulanmamış sunucuda tablo/işlev yoktur: o da kapalı sayılır)
  begin perform private.push_url(); fails := fails || 'anon_push_url_acik; ';
  exception when insufficient_privilege or undefined_function then passed := passed + 1; end;
  begin perform 1 from private.config; fails := fails || 'anon_config_acik; ';
  exception when insufficient_privilege or undefined_table then passed := passed + 1; end;
  begin perform public.push_hook_secret(); fails := fails || 'anon_bildirim_anahtari_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  -- Değişiklik 49: misafir hata raporu yazamaz
  begin insert into public.crash_reports(app_version, error) values ('t', 'test');
    fails := fails || 'anon_hata_raporu_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin insert into public.crash_reports(error, created_at) values ('t', now() + interval '1 year');
    fails := fails || 'hata_raporu_tarihi_yazilabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin insert into public.kaza_prayers(user_id, prayer_type, owed_count, completed_count) values (u, 'FAJR', 1, 0);
    fails := fails || 'anon_kaza_yazabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin insert into public.daily_prayers(user_id, prayer_date, fajr) values (u, '2000-01-02', 'PRAYED');
    fails := fails || 'anon_namaz_yazabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  reset role;

  -- Giriş yapmış kullanıcı u olarak
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;

  -- Girişli kullanıcı hata raporu yazabilir (kimliksiz; değişiklik 49)
  begin insert into public.crash_reports(app_version, error) values ('t', 'test'); passed := passed + 1;
  exception when others then fails := fails || 'auth_hata_raporu: ' || sqlerrm || '; '; end;

  -- 2) Normal Pro akışı çalışır, iç fonksiyon çağrılamaz
  begin perform public.my_pro_status(); passed := passed + 1;
  exception when others then fails := fails || 'auth_my_pro_status: ' || sqlerrm || '; '; end;
  begin perform private.retry_push_events(); fails := fails || 'auth_retry_push_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  -- Bildirim adresi ayarı okunamaz (geçiş 47 henüz uygulanmamış sunucuda tablo/işlev yoktur: o da kapalı sayılır)
  begin perform private.push_url(); fails := fails || 'auth_push_url_acik; ';
  exception when insufficient_privilege or undefined_function then passed := passed + 1; end;
  begin perform 1 from private.config; fails := fails || 'auth_config_acik; ';
  exception when insufficient_privilege or undefined_table then passed := passed + 1; end;
  begin perform public.push_hook_secret(); fails := fails || 'auth_bildirim_anahtari_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  -- Test listesinde olmayan kullanıcı: Pro test işlemleri ve Pro kodu reddedilir
  reset role;
  delete from private.pro_testers where user_id = u; -- sonunda geri alınır
  set local role authenticated;
  begin perform public.test_restart_trial(); fails := fails || 'test_restart_trial_listesize_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin perform public.test_remove_pro(); fails := fails || 'test_remove_pro_listesize_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin perform public.expire_pro_test(); fails := fails || 'expire_pro_test_listesize_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin perform public.redeem_pro_code('1'); fails := fails || 'pro_kodu_listesize_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin if public.am_i_pro_tester() then fails := fails || 'am_i_pro_tester_yanlis_true; '; else passed := passed + 1; end if;
  exception when others then fails := fails || 'am_i_pro_tester: ' || sqlerrm || '; '; end;
  -- Test listesindeki kullanıcı: test işlemi çalışır
  reset role;
  insert into private.pro_testers(user_id) values (u);
  set local role authenticated;
  begin perform public.test_remove_pro(); passed := passed + 1;
  exception when others then fails := fails || 'test_remove_pro_listedekine_kapali: ' || sqlerrm || '; '; end;

  -- 3) pool_events: yalnızca izinli 6 sütun; tarih yazılamaz; değiştirme/silme yok
  -- Dua yalnızca hazır metinlerden olabilir (48): serbest metin reddedilir. Blok her durumda hata ile
  -- biter (eklenen satır geri alınır, hız sınırını etkilemez). Geçiş 48 uygulanmamış sunucuda başarısız olur.
  begin insert into public.pool_events(pool_id, sender_id, event_type, message) values (p, u, 'DUA', 'test');
    raise exception 'dua_serbest_metin_kabul_edildi';
  exception when others then
    if sqlerrm = 'dua_not_preset' then passed := passed + 1;
    else fails := fails || 'dua_hazir_metin_denetimi: ' || sqlerrm || '; '; end if;
  end;
  begin insert into public.pool_events(pool_id, sender_id, event_type, message)
      values (p, u, 'DUA', 'Rabbim sana ve ailene afiyet, kalbine inşirah, hanene bereket ihsan eylesin.');
    passed := passed + 1;
  exception when others then fails := fails || 'pe_insert_6sutun: ' || sqlerrm || '; '; end;
  begin insert into public.pool_events(pool_id, sender_id, event_type, message) values (p, u, 'DUA', '');
    fails := fails || 'dua_hiz_siniri_calismadi; ';
  exception when sqlstate 'P0001' then
    if sqlerrm = 'rate_limited' then passed := passed + 1;
    else fails := fails || 'dua_hiz_siniri: ' || sqlerrm || '; '; end if;
  end;
  begin insert into public.pool_events(pool_id, sender_id, event_type, created_at) values (p, u, 'KAZA', now() - interval '2 days');
    fails := fails || 'pe_created_at_yazilabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin update public.pool_events set message = 'x' where pool_id = p; fails := fails || 'pe_update_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin delete from public.pool_events where pool_id = p; fails := fails || 'pe_delete_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin insert into public.pool_events(pool_id, sender_id, event_type) values (p, u, 'MEMBER_JOINED');
    fails := fails || 'pe_sistem_olayi_yazilabiliyor; ';
  exception when insufficient_privilege or check_violation then passed := passed + 1; end;

  -- 4) Gizlilik: başkasının kaza kayıtları görünmez
  select count(*) into n from public.kaza_prayers where user_id <> u;
  if n <> 0 then fails := fails || 'baskasinin_kazasi_gorunuyor; '; else passed := passed + 1; end if;
  reset role;

  -- 5) Erkek üyede "Muaf" kaydedilmez (NONE'a çevrilir)
  select m.user_id into male from public.pool_members m
   where m.gender = 'm' or (m.gender is null and m.role_title in ('Aile Reisi','Baba','Oğlu','Babası','Dedesi','Damadı'))
   limit 1;
  if male is null then
    skipped := skipped || 'erkek_muaf(erkek uye yok); ';
  else
    perform set_config('request.jwt.claims', json_build_object('sub', male, 'role', 'authenticated')::text, true);
    set local role authenticated;
    insert into public.daily_prayers(user_id, prayer_date, fajr) values (male, (now() at time zone 'Europe/Istanbul')::date, 'EXCUSED')
      on conflict (user_id, prayer_date) do update set fajr = excluded.fajr;
    if (select fajr from public.daily_prayers where user_id = male and prayer_date = (now() at time zone 'Europe/Istanbul')::date) <> 'NONE' then
      fails := fails || 'erkek_muaf_kaydedildi; ';
    else passed := passed + 1; end if;
    reset role;
  end if;

  -- 6) Cihaz dili: yalnızca 'tr' / 'en' kaydedilir; verilmezse Türkçe (eski sürümler)
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    insert into public.devices(user_id, fcm_token, platform, lang)
      values (u, 'ci-dil-testi-gecersiz-0000000000000000001', 'android', 'de');
    fails := fails || 'cihaz_dili_gecersiz_kabul; ';
  exception when check_violation then passed := passed + 1;
  end;
  insert into public.devices(user_id, fcm_token, platform)
    values (u, 'ci-dil-testi-varsayilan-00000000000000002', 'android');
  if (select lang from public.devices where fcm_token = 'ci-dil-testi-varsayilan-00000000000000002') is distinct from 'tr' then
    fails := fails || 'cihaz_dili_varsayilan_tr_degil; ';
  else passed := passed + 1; end if;

  -- 7) Açık rıza tarihi: yalnızca sunucu saatiyle, yalnızca kendi kaydına yazılır; elle tarih yazılamaz
  begin
    if public.record_acik_riza() between now() - interval '1 minute' and now() + interval '1 minute'
    then passed := passed + 1; else fails := fails || 'acik_riza_tarihi_yanlis; '; end if;
  exception when others then fails := fails || 'acik_riza_kaydi: ' || sqlerrm || '; '; end;
  begin update public.profiles set acik_riza_at = '2000-01-01' where id = u;
    fails := fails || 'acik_riza_elle_yazilabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  -- "Okudum" beyan tarihi de sunucu saatiyle yazılır (gönderilen tarih yok sayılır)
  update public.profiles set kvkk_consent_at = '2000-01-01' where id = u;
  reset role;
  if (select kvkk_consent_at from public.profiles where id = u) between now() - interval '1 minute' and now() + interval '1 minute'
  then passed := passed + 1; else fails := fails || 'beyan_tarihi_elle_yazilabiliyor; '; end if;
  set local role authenticated;
  begin perform acik_riza_at from public.profiles where id = u; -- rıza tarihi aileye/API'ye görünmez
    fails := fails || 'acik_riza_okunabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  reset role;
  set local role anon;
  begin perform public.record_acik_riza(); fails := fails || 'anon_acik_riza_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  reset role;
  -- 7b) Rıza, okunan metnin sürümüyle yazılır: güncelden eski sürümle kayıt yazılmaz (46)
  rv := private.riza_version();
  set local role authenticated;
  if public.record_acik_riza(rv - 1) is null then passed := passed + 1;
  else fails := fails || 'eski_metne_riza_yazildi; '; end if;
  if public.record_acik_riza(null::int) is null then passed := passed + 1;
  else fails := fails || 'surumsuz_riza_yazildi; '; end if;
  begin
    if public.record_acik_riza(rv) between now() - interval '1 minute' and now() + interval '1 minute'
    then passed := passed + 1; else fails := fails || 'guncel_metne_riza_yazilmadi; '; end if;
  exception when others then fails := fails || 'riza_surumlu_kayit: ' || sqlerrm || '; '; end;
  reset role;
  set local role anon;
  begin perform public.record_acik_riza(1); fails := fails || 'anon_surumlu_riza_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  reset role;

  -- 8) "5 vaktin hepsini kıldı": sunucu gün başına bir kez aile olayı üretir; uygulama kendisi gönderemez
  delete from private.all_prayed_log where user_id = u; -- sonunda geri alınır
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin insert into public.pool_events(pool_id, sender_id, event_type) values (p, u, 'ALL_PRAYED');
    fails := fails || 'all_prayed_istemciden_yazilabiliyor; ';
  exception when insufficient_privilege or check_violation then passed := passed + 1; end;
  insert into public.daily_prayers(user_id, prayer_date, fajr, dhuhr, asr, maghrib, isha)
    values (u, (now() at time zone 'Europe/Istanbul')::date, 'PRAYED', 'PRAYED', 'PRAYED', 'PRAYED', 'PRAYED')
    on conflict (user_id, prayer_date) do update
      set fajr = 'PRAYED', dhuhr = 'PRAYED', asr = 'PRAYED', maghrib = 'PRAYED', isha = 'PRAYED';
  select count(*) into n from public.pool_events
   where sender_id = u and event_type = 'ALL_PRAYED' and created_at > now() - interval '1 minute';
  if n < 1 then fails := fails || 'all_prayed_olayi_olusmadi; '; else passed := passed + 1; end if;
  -- İşareti kaldırıp yeniden koymak ikinci bildirim üretmez
  update public.daily_prayers set isha = 'NONE' where user_id = u and prayer_date = (now() at time zone 'Europe/Istanbul')::date;
  update public.daily_prayers set isha = 'PRAYED' where user_id = u and prayer_date = (now() at time zone 'Europe/Istanbul')::date;
  if (select count(*) from public.pool_events where sender_id = u and event_type = 'ALL_PRAYED'
       and created_at > now() - interval '1 minute') <> n then
    fails := fails || 'all_prayed_tekrar_gonderildi; ';
  else passed := passed + 1; end if;
  -- Eski bir gün tamamlanınca bildirim yok
  -- (Geçmiş gün artık yazılamaz; yazılabilseydi de bildirim olmamalı)
  begin
    insert into public.daily_prayers(user_id, prayer_date, fajr, dhuhr, asr, maghrib, isha)
      values (u, '2000-01-03', 'PRAYED', 'PRAYED', 'PRAYED', 'PRAYED', 'PRAYED')
      on conflict (user_id, prayer_date) do update
        set fajr = 'PRAYED', dhuhr = 'PRAYED', asr = 'PRAYED', maghrib = 'PRAYED', isha = 'PRAYED';
    fails := fails || 'gecmis_gun_yazilabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  if (select count(*) from public.pool_events where sender_id = u and event_type = 'ALL_PRAYED'
       and created_at > now() - interval '1 minute') <> n then
    fails := fails || 'all_prayed_eski_gun_bildirildi; ';
  else passed := passed + 1; end if;
  -- Muaf vakti olan gün ve ileri tarih (bugün+2) bildirilmez
  begin
    insert into public.daily_prayers(user_id, prayer_date, fajr, dhuhr, asr, maghrib, isha)
      values (u, (now() at time zone 'Europe/Istanbul')::date + 2, 'PRAYED', 'PRAYED', 'PRAYED', 'PRAYED', 'PRAYED')
      on conflict (user_id, prayer_date) do update
        set fajr = 'PRAYED', dhuhr = 'PRAYED', asr = 'PRAYED', maghrib = 'PRAYED', isha = 'PRAYED';
    fails := fails || 'ileri_tarih_yazilabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  insert into public.daily_prayers(user_id, prayer_date, fajr, dhuhr, asr, maghrib, isha)
    values (u, (now() at time zone 'Europe/Istanbul')::date - 1, 'PRAYED', 'PRAYED', 'EXCUSED', 'PRAYED', 'PRAYED')
    on conflict (user_id, prayer_date) do update
      set fajr = 'PRAYED', dhuhr = 'PRAYED', asr = 'EXCUSED', maghrib = 'PRAYED', isha = 'PRAYED';
  if (select count(*) from public.pool_events where sender_id = u and event_type = 'ALL_PRAYED'
       and created_at > now() - interval '1 minute') <> n then
    fails := fails || 'all_prayed_muaf_ya_da_ileri_tarih_bildirildi; ';
  else passed := passed + 1; end if;
  -- Tekrar önleme kaydı istemciden okunamaz
  begin perform 1 from private.all_prayed_log limit 1; fails := fails || 'all_prayed_kaydi_okunabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  reset role;
  -- Açık rızası kayıtlı değilse aileye bildirim üretilmez
  update public.profiles set acik_riza_at = null where id = u;
  delete from private.all_prayed_log where user_id = u;
  set local role authenticated;
  update public.daily_prayers set isha = 'NONE' where user_id = u and prayer_date = (now() at time zone 'Europe/Istanbul')::date;
  update public.daily_prayers set isha = 'PRAYED' where user_id = u and prayer_date = (now() at time zone 'Europe/Istanbul')::date;
  if (select count(*) from public.pool_events where sender_id = u and event_type = 'ALL_PRAYED'
       and created_at > now() - interval '1 minute') <> n then
    fails := fails || 'all_prayed_rizasiz_bildirildi; ';
  else passed := passed + 1; end if;
  reset role;

  -- 10a) Aile üyesi başkasının yalnızca bugün/dün kaydını görür, eski geçmişini göremez
  select m2.user_id into male from public.pool_members m2 where m2.pool_id = p and m2.user_id <> u limit 1;
  if male is null then
    skipped := skipped || 'aile_gecmisi(ikinci uye yok); ';
  else
    -- Görünürlük rızaya bağlı (44): ikinci üyeye geçici rıza
    update public.profiles set acik_riza_at = now(), acik_riza_version = private.riza_version() where id = male;
    insert into public.daily_prayers(user_id, prayer_date, fajr) values
      (male, (now() at time zone 'Europe/Istanbul')::date, 'PRAYED'), (male, '2001-01-01', 'PRAYED')
      on conflict (user_id, prayer_date) do update set fajr = 'PRAYED';
    -- Muaf C (62): tablo doğrudan yalnız kendi satırını okutur; aile bugünü family_day_prayers (60) ile görür.
    -- 62 olmayan veritabanında eski kural sınanır (aynı dosya iki veritabanında koşar).
    kisitli := not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'daily_prayers'
                             and policyname = 'daily_prayers_select' and qual like '%shares_pool_with%');
    perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
    set local role authenticated;
    if kisitli then
      if (select count(*) from public.daily_prayers where user_id = male) <> 0 then
        fails := fails || 'aile_ham_kaydi_okuyor; ';
      elsif (select count(*) from public.family_day_prayers('2001-01-01') f where f.user_id = male) <> 0 then
        fails := fails || 'aile_eski_gecmisi_gorunuyor; ';
      elsif (select count(*) from public.family_day_prayers((now() at time zone 'Europe/Istanbul')::date) f where f.user_id = male) <> 1 then
        fails := fails || 'aile_bugunu_goremiyor; ';
      else passed := passed + 1; end if;
    elsif (select count(*) from public.daily_prayers where user_id = male and prayer_date = '2001-01-01') <> 0 then
      fails := fails || 'aile_eski_gecmisi_gorunuyor; ';
    elsif (select count(*) from public.daily_prayers where user_id = male and prayer_date = (now() at time zone 'Europe/Istanbul')::date) <> 1 then
      fails := fails || 'aile_bugunu_goremiyor; ';
    else passed := passed + 1; end if;
    reset role;
  end if;

  -- 10a2) Muaf yalnız kişinin kendisine görünür (60): aile family_day_prayers ile başkasının Muaf'ını boş görür.
  -- Geçiş 60 uygulanmamış sunucuda atlanır; Muaf'ı sunucunun kabul ettiği (erkek sayılmayan) ikinci üye gerekir.
  if to_regprocedure('public.family_day_prayers(date)') is null then
    skipped := skipped || 'muaf_gizli(60 yok); ';
  else
    select m2.user_id into fem from public.pool_members m2 where m2.pool_id = p and m2.user_id <> u
       and not (m2.gender = 'm' or (m2.gender is null and m2.role_title in ('Aile Reisi','Baba','Oğlu','Babası','Dedesi','Damadı')))
     limit 1;
    if fem is null then
      skipped := skipped || 'muaf_gizli(kadin uye yok); ';
    else
      update public.profiles set acik_riza_at = now(), acik_riza_version = private.riza_version() where id = fem;
      insert into public.daily_prayers(user_id, prayer_date, fajr) values (fem, (now() at time zone 'Europe/Istanbul')::date, 'EXCUSED')
        on conflict (user_id, prayer_date) do update set fajr = 'EXCUSED';
      perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
      set local role authenticated;
      if (select f.fajr from public.family_day_prayers((now() at time zone 'Europe/Istanbul')::date) f where f.user_id = fem) is distinct from 'NONE' then
        fails := fails || 'aile_muafi_goruyor; ';
      else passed := passed + 1; end if;
      reset role;
      perform set_config('request.jwt.claims', json_build_object('sub', fem, 'role', 'authenticated')::text, true);
      set local role authenticated;
      if (select f.fajr from public.family_day_prayers((now() at time zone 'Europe/Istanbul')::date) f where f.user_id = fem) is distinct from 'EXCUSED' then
        fails := fails || 'kisi_kendi_muafini_goremiyor; ';
      else passed := passed + 1; end if;
      reset role;
    end if;
    perform set_config('request.jwt.claims', '', true);
    set local role anon;
    begin perform public.family_day_prayers(current_date); fails := fails || 'anon_aile_kayitlari_acik; ';
    exception when insufficient_privilege then passed := passed + 1; end;
    reset role;
  end if;

  -- 10b) Bildirim teslim kaydı (41) ve rıza durumu (41, 42)
  perform set_config('request.jwt.claims', '', true); -- kimliksiz: yalnızca izin hatası kabul edilir
  set local role anon;
  begin perform public.my_consent_status(); fails := fails || 'anon_riza_durumu_acik; ';
  exception when insufficient_privilege then
    if sqlerrm like 'permission denied%' then passed := passed + 1;
    else fails := fails || 'anon_riza_durumu_izin_yerine_fonksiyon_icinde_durdu; '; end if;
  end;
  begin perform public.push_delivered_tokens(0); fails := fails || 'anon_teslim_listesi_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin perform public.push_delivered_tokens(0); fails := fails || 'uye_teslim_listesi_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin perform public.mark_push_delivered(0, array['x']); fails := fails || 'uye_teslim_yazabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin perform 1 from private.push_deliveries limit 1; fails := fails || 'teslim_tablosu_okunabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  begin update public.profiles set acik_riza_version = 99 where id = u; fails := fails || 'riza_surumu_yazilabiliyor; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  -- Bölüm 7'de beyan tarihi yazıldı, bölüm 8'de açık rıza silindi: tarih dolu, rıza yok dönmeli
  begin
    if (public.my_consent_status()->>'profil') = 'true' and (public.my_consent_status()->>'beyan_at') is not null
       and (public.my_consent_status()->>'riza') = 'false' and (public.my_consent_status()->>'riza_at') is null
    then passed := passed + 1; else fails := fails || 'riza_durumu_yanlis; '; end if;
  exception when others then fails := fails || 'riza_durumu_hata(' || sqlstate || '); '; end;
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
  begin
    if (public.my_consent_status()->>'profil') = 'false' then passed := passed + 1;
    else fails := fails || 'profilsiz_hesap_ayirt_edilmiyor; '; end if;
  exception when others then fails := fails || 'profilsiz_riza_durumu_hata(' || sqlstate || '); '; end;
  reset role;
  -- Rıza tarihleri doğrudan okunamaz (yalnızca kişinin kendi rıza durumu işlevinden)
  if has_column_privilege('authenticated', 'public.profiles', 'acik_riza_at', 'select')
  then fails := fails || 'riza_sutunu_dogrudan_okunabiliyor; ';
  else passed := passed + 1; end if;

  -- 10c) Rızası olmayanın olayı düşer, kaydı aileye görünmez (44). Bölüm 8'de u'nun rızası silindi.
  select m2.user_id into male from public.pool_members m2 where m2.pool_id = p and m2.user_id <> u limit 1;
  insert into public.daily_prayers(user_id, prayer_date, fajr) values (u, (now() at time zone 'Europe/Istanbul')::date, 'PRAYED')
    on conflict (user_id, prayer_date) do update set fajr = 'PRAYED';
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    insert into public.pool_events(pool_id, sender_id, event_type, prayer) values (p, u, 'PRAYED', 'ISHA');
    if (select count(*) from public.pool_events where sender_id = u and prayer = 'ISHA' and created_at > now() - interval '1 minute') = 0
    then passed := passed + 1; else fails := fails || 'rizasiz_olay_dusmedi; '; end if;
  exception when others then fails := fails || 'rizasiz_olay_hata(' || sqlstate || '); '; end;
  reset role;
  if male is null then
    fails := fails || 'rizasiz_gorunurluk_sinanamadi(ikinci uye yok); ';
  else
    perform set_config('request.jwt.claims', json_build_object('sub', male, 'role', 'authenticated')::text, true);
    set local role authenticated;
    if (select count(*) from public.daily_prayers where user_id = u) = 0 then passed := passed + 1;
    else fails := fails || 'rizasiz_kayit_aileye_gorunuyor; '; end if;
    reset role;
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);

  -- 10d) Sunucu Pro kilidi (45): anahtar kapalıyken değişiklik yok; açıkken ücretsizin olayı düşer, ona bildirim gitmez
  reset role;
  update public.profiles set acik_riza_at = now(), acik_riza_version = private.riza_version(),
         pro_until = null, pro_paid_until = null where id = u;
  update public.profiles set pro_paid_until = null where id = (select owner_id from public.pools where id = p);
  update private.flags set value = false where key = 'pro_enforced';
  if cardinality(public.push_allowed_recipients(array[u])) = 1 then passed := passed + 1;
  else fails := fails || 'pro_kilidi_kapaliyken_alici_elendi; '; end if;
  update private.flags set value = true where key = 'pro_enforced';
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    insert into public.pool_events(pool_id, sender_id, event_type, prayer) values (p, u, 'MISSED', 'DHUHR');
    if (select count(*) from public.pool_events where sender_id = u and event_type = 'MISSED' and prayer = 'DHUHR'
         and created_at > now() - interval '1 minute') = 0
    then passed := passed + 1; else fails := fails || 'ucretsiz_olay_dusmedi; '; end if;
  exception when others then fails := fails || 'ucretsiz_olay_hata(' || sqlstate || '); '; end;
  begin perform public.push_allowed_recipients(array[u]); fails := fails || 'uye_alici_listesi_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  reset role;
  if cardinality(public.push_allowed_recipients(array[u])) = 0 then passed := passed + 1;
  else fails := fails || 'ucretsize_bildirim_gidiyor; '; end if;
  -- u başkasının havuzundaysa Pro durumu havuz sahibinden gelir (aile Pro'su); ikisini de Pro yap
  update public.profiles set pro_until = now() + interval '1 day'
   where id in (u, (select owner_id from public.pools where id = p));
  if cardinality(public.push_allowed_recipients(array[u])) = 1 then passed := passed + 1;
  else fails := fails || 'pro_kisiye_bildirim_gitmiyor; '; end if;
  set local role anon;
  begin perform public.push_allowed_recipients(array[u]); fails := fails || 'anon_alici_listesi_acik; ';
  exception when insufficient_privilege then passed := passed + 1; end;
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);

  -- 8b) Yönetim uygulaması ve eski Play satın alma yapısı kaldırıldı (65): işlevler ve tablolar yok.
  --     65 uygulanmadıysa atlanır.
  if exists (select 1 from pg_proc pr join pg_namespace ns on ns.oid = pr.pronamespace
              where ns.nspname in ('public', 'private')
                and (pr.proname like 'admin\_%' or pr.proname in ('is_admin', 'apply_play_purchase', 'revoke_play_purchase', 'play_entitled', 'play_refresh_pro')))
     or to_regclass('private.admins') is not null or to_regclass('private.admin_app_release') is not null
     or to_regclass('private.play_purchases') is not null then
    skipped := skipped || 'yonetim_ve_play_duruyor(65 yok); ';
  else passed := passed + 1; end if;

  -- 8c) Sürüm / son açılış kaydı ve pro_plan sütunu kaldırıldı (66). 66 uygulanmadıysa atlanır.
  if to_regprocedure('public.report_app_version(text,integer)') is not null
     or exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'profiles'
                 and column_name in ('app_version', 'app_seen_at', 'pro_plan')) then
    skipped := skipped || 'surum_kaydi_ve_pro_plan_duruyor(66 yok); ';
  else passed := passed + 1; end if;

  -- 8d) Çocuk haftalık karnesi (58): misafir çağıramaz; yalnız ebeveyn (reis/eşi) görür; hediye işareti
  -- ortak. Geçiş 58 uygulanmamış sunucuda atlanır.
  declare
    ow uuid; c uuid; st int; gv boolean;
    wk date := (now() at time zone 'Europe/Istanbul')::date
               - (extract(isodow from (now() at time zone 'Europe/Istanbul')::date)::int - 1) - 7;
  begin
    set local role anon;
    begin perform public.child_week_stars(p, wk); fails := fails || 'anon_cocuk_karnesi_acik; ';
    exception when insufficient_privilege then passed := passed + 1; end;
    reset role;
    select owner_id into ow from public.pools where id = p;
    select m.user_id into c from public.pool_members m
     where m.pool_id = p and m.user_id <> ow and m.role_title <> 'Eşi' limit 1;
    if c is null then
      skipped := skipped || 'cocuk_karnesi(uye yok); ';
    else
      update public.pool_members set icon = '👦🌱' where pool_id = p and user_id = c;
      update public.profiles set acik_riza_at = now(), acik_riza_version = private.riza_version() where id = c;
      insert into public.daily_prayers(user_id, prayer_date, fajr, dhuhr, asr, maghrib, isha)
        values (c, wk, 'PRAYED', 'PRAYED', 'PRAYED', 'PRAYED', 'PRAYED')
        on conflict (user_id, prayer_date) do update
          set fajr = 'PRAYED', dhuhr = 'PRAYED', asr = 'PRAYED', maghrib = 'PRAYED', isha = 'PRAYED';
      -- Reis: çocuğu görür (tam gün 6 yıldız), işaretler, işaret görünür
      perform set_config('request.jwt.claims', json_build_object('sub', ow, 'role', 'authenticated')::text, true);
      set local role authenticated;
      select s.stars, s.given into st, gv from public.child_week_stars(p, wk) s where s.child_id = c;
      if st >= 6 and gv = false then passed := passed + 1; else fails := fails || 'cocuk_karnesi_reis_goremiyor; '; end if;
      perform public.mark_child_reward_given(p, c, wk);
      select s.given into gv from public.child_week_stars(p, wk) s where s.child_id = c;
      if gv then passed := passed + 1; else fails := fails || 'cocuk_hediye_isareti_kalmadi; '; end if;
      reset role;
      -- Gizlilik sınırı: 🌱 simgesi olmayan üye ve açık rızası olmayan çocuk listelenmez
      update public.pool_members set icon = '👦' where pool_id = p and user_id = c;
      perform set_config('request.jwt.claims', json_build_object('sub', ow, 'role', 'authenticated')::text, true);
      set local role authenticated;
      if exists (select 1 from public.child_week_stars(p, wk) s where s.child_id = c)
      then fails := fails || 'cocuk_karnesi_simgesiz_uye_listelendi; '; else passed := passed + 1; end if;
      reset role;
      update public.pool_members set icon = '👦🌱' where pool_id = p and user_id = c;
      update public.profiles set acik_riza_at = null where id = c;
      perform set_config('request.jwt.claims', json_build_object('sub', ow, 'role', 'authenticated')::text, true);
      set local role authenticated;
      if exists (select 1 from public.child_week_stars(p, wk) s where s.child_id = c)
      then fails := fails || 'cocuk_karnesi_rizasiz_cocuk_listelendi; '; else passed := passed + 1; end if;
      -- Geçersiz hafta (pazartesi değil) reddedilir
      begin perform public.child_week_stars(p, wk + 1); fails := fails || 'cocuk_karnesi_gecersiz_hafta; ';
      exception when invalid_parameter_value then passed := passed + 1; end;
      -- 2 haftadan eski hafta reddedilir (aile görünürlüğü dar)
      begin perform public.child_week_stars(p, wk - 21); fails := fails || 'cocuk_karnesi_eski_hafta_acik; ';
      exception when invalid_parameter_value then passed := passed + 1; end;
      reset role;
      -- Çocuk (ebeveyn değil): göremez, işaretleyemez
      perform set_config('request.jwt.claims', json_build_object('sub', c, 'role', 'authenticated')::text, true);
      set local role authenticated;
      begin perform public.child_week_stars(p, wk); fails := fails || 'cocuk_karnesi_ebeveyn_disina_acik; ';
      exception when insufficient_privilege then passed := passed + 1; end;
      begin perform public.mark_child_reward_given(p, c, wk); fails := fails || 'cocuk_hediye_ebeveyn_disina_acik; ';
      exception when insufficient_privilege then passed := passed + 1; end;
      reset role;
    end if;
  exception when undefined_function then
    reset role;
    skipped := skipped || 'cocuk_karnesi(gecis 58 yok); ';
  end;

  -- 8e) Muaf haftası kaydı (67): kişi kendi satırını yazar ve okur; aile üyesi ve misafir okuyamaz, değiştiremez
  begin
    select m2.user_id into o from public.pool_members m2 where m2.pool_id = p and m2.user_id <> u limit 1;
    perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
    set local role authenticated;
    insert into public.muaf_week(user_id, start_date, pre_marked) values (u, (now() at time zone 'Europe/Istanbul')::date, 'fajr')
      on conflict (user_id) do update set start_date = excluded.start_date, broken_on = null, pre_marked = excluded.pre_marked;
    select count(*) into n from public.muaf_week where user_id = u and pre_marked = 'fajr';
    if n = 1 then passed := passed + 1; else fails := fails || 'muaf_haftasi_kendi_satiri_okunamadi; '; end if;
    begin insert into public.muaf_week(user_id, start_date) values (o, current_date);
      fails := fails || 'muaf_haftasi_baskasi_adina_yazildi; ';
    exception when insufficient_privilege then passed := passed + 1; end;
    begin update public.muaf_week set user_id = o where user_id = u;
      fails := fails || 'muaf_haftasi_sahibi_degistirildi; ';
    exception when insufficient_privilege then passed := passed + 1; end;
    begin delete from public.muaf_week where user_id = u;
      fails := fails || 'muaf_haftasi_silinebiliyor; ';
    exception when insufficient_privilege then passed := passed + 1; end;
    reset role;
    perform set_config('request.jwt.claims', json_build_object('sub', o, 'role', 'authenticated')::text, true);
    set local role authenticated;
    select count(*) into n from public.muaf_week where user_id = u;
    if n = 0 then passed := passed + 1; else fails := fails || 'muaf_haftasi_aile_okuyor; '; end if;
    update public.muaf_week set broken_on = current_date where user_id = u;
    get diagnostics n = row_count;
    if n = 0 then passed := passed + 1; else fails := fails || 'muaf_haftasi_aile_degistiriyor; '; end if;
    reset role;
    set local role anon;
    begin perform 1 from public.muaf_week limit 1; fails := fails || 'muaf_haftasi_misafire_acik; ';
    exception when insufficient_privilege then passed := passed + 1; end;
    reset role;
  exception when undefined_table then
    reset role;
    skipped := skipped || 'muaf_haftasi(gecis 67 yok); ';
  end;

  -- 9) Kaza kaydı olan hesap silinebilir (özet tetikleyicisi silmeyi bozmaz); en sonda, geri alınır
  insert into public.kaza_prayers(user_id, prayer_type, owed_count, completed_count) values (u, 'ASR', 2, 1)
    on conflict (user_id, prayer_type) do update set owed_count = excluded.owed_count + 1;
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    perform public.delete_my_account();
    reset role;
    if exists (select 1 from public.profiles where id = u) or exists (select 1 from public.kaza_summary where user_id = u)
    then fails := fails || 'hesap_silme_veri_kaldi; '; else passed := passed + 1; end if;
    -- Muaf haftası satırı da hesapla birlikte silinir (67; tablo yoksa bakılmaz)
    if to_regclass('public.muaf_week') is not null then
      execute 'select count(*) from public.muaf_week where user_id = $1' into n using u;
      if n = 0 then passed := passed + 1; else fails := fails || 'hesap_silme_muaf_haftasi_kaldi; '; end if;
    end if;
  exception when others then
    reset role;
    fails := fails || 'kazali_hesap_silinemiyor(' || sqlstate || '); ';
  end;

  if fails = '' then
    raise exception 'SONUC: OK % test gecti (geri alindi). Atlanan: %. UYARI: %', passed,
      coalesce(nullif(skipped, ''), 'yok'), coalesce(nullif(uyari, ''), 'yok');
  else
    raise exception 'SONUC: HATA % gecti; basarisiz: % Atlanan: %. UYARI: %', passed, fails,
      coalesce(nullif(skipped, ''), 'yok'), coalesce(nullif(uyari, ''), 'yok');
  end if;
end $$;
