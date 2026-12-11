import 'package:aile_ile_namaz/gender_gate.dart';
import 'package:aile_ile_namaz/karne_badges.dart';
import 'package:aile_ile_namaz/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// Cinsiyet kuralları: "Aile Reisi" ünvanı cinsiyet belirtmez; kadında Cuma rozeti yoktur.
void main() {
  test('Cinsiyet reisin seçiminden ya da cinsiyet belirten ünvandan gelir; simgeden tahmin edilmez', () {
    Member mem(String role, String icon, [String? g]) =>
        Member(userId: 'u', name: '', roleTitle: role, icon: icon, gender: g);
    expect(genderOf(mem('Aile Reisi', '🏡')), isNull); // seçilmedi: Muaf kapalı
    expect(genderOf(mem('Aile Reisi', '🏡', 'f')), 'f');
    expect(genderOf(mem('Aile Reisi', '🏡', 'm')), 'm');
    expect(genderOf(mem('Eşi', '🧕')), isNull); // simge cinsiyet sayılmaz
    expect(genderOf(mem('Anne', '🏡')), 'f');
    expect(genderOf(mem('Baba', '🧔')), 'm');
    expect(genderOfIcon('🏡'), isNull);
  });

  test('Çift teyit: cinsiyet açık seçilmiş, simge ve ünvan ona uygun; nötr simge sayılmaz', () {
    expect(genderConfirmed(gender: 'f', icon: '🧕', title: 'Eşi'), isTrue);
    expect(genderConfirmed(gender: 'f', icon: kidGirl, title: 'Kızı'), isTrue);
    expect(genderConfirmed(gender: 'm', icon: kidBoy, title: 'Oğlu'), isTrue);
    expect(genderConfirmed(gender: null, icon: '🧕', title: 'Eşi'), isFalse); // simge tek başına yetmez
    expect(genderConfirmed(gender: 'f', icon: '🧔', title: 'Eşi'), isFalse); // simge uymuyor
    expect(genderConfirmed(gender: 'f', icon: '🏡', title: 'Aile Reisi'), isFalse); // nötr simge
    expect(genderConfirmed(gender: 'm', icon: '👨', title: 'Kızı'), isFalse); // ünvan uymuyor
    expect(genderConfirmed(gender: 'f', icon: '👩', title: 'Ayşe'), isTrue); // yazılan isim cinsiyet belirtmez
  });

  test('Ailede teyidi eksik üyeler; tek kişide kapı yok', () {
    Member mem(String id, String role, String icon, [String? g]) =>
        Member(userId: id, name: '', roleTitle: role, icon: icon, gender: g);
    final reis = mem('r', 'Aile Reisi', '🏡', 'm');
    final esi = mem('e', 'Eşi', '🧕', 'f');
    final kiz = mem('k', 'Kızı', kidGirl);
    expect(membersNeedingGender([reis]), isEmpty);
    expect(membersNeedingGender([reis, esi, kiz]).map((m) => m.userId), ['r', 'k']);
    expect(membersNeedingGender([mem('r', 'Aile Reisi', '👨', 'm'), esi]), isEmpty);
  });

  test('Reis kapısı: yalnız reiste ve eksik varken açık; temizlenince kapanır', () {
    Member mem(String id, String icon, [String? g]) => Member(userId: id, name: '', roleTitle: 'Aile Ferdi', icon: icon, gender: g);
    final ms = [mem('r', '👨', 'm'), mem('k', '🧕')];
    GenderGate.update(isReis: false, members: ms);
    expect(GenderGate.pending.value, 0);
    GenderGate.update(isReis: true, members: ms);
    expect(GenderGate.pending.value, 1);
    GenderGate.clear();
    expect(GenderGate.pending.value, 0);
    GenderGate.update(isReis: true, members: [ms.first]); // tek kişi: kapı yok
    expect(GenderGate.pending.value, 0);
  });

  test('Reisin açık teyidi (73): tutarlı kayıt teyitsizse kapı açılır; üye bekler', () {
    Member mem(String id, String role, String icon, String? g, bool? ok) =>
        Member(userId: id, name: '', roleTitle: role, icon: icon, gender: g, reisConfirmed: ok);
    final reis = mem('r', 'Aile Reisi', '🧔', 'm', true);
    final kiz = mem('k', 'Kızı', kidGirl, 'f', false); // tutarlı ama reis teyit etmedi
    expect(memberGenderOk(kiz), isFalse);
    expect(memberGenderOk(mem('k', 'Kızı', kidGirl, 'f', null)), isTrue); // eski sunucu: yalnız tutarlılık
    expect(membersNeedingGender([reis, kiz]).map((m) => m.userId), ['k']);
    GenderGate.update(isReis: false, members: [reis, kiz], myId: 'k');
    expect(GenderGate.waiting.value, isTrue);
    expect(GenderGate.active, isTrue);
    GenderGate.update(isReis: false, members: [reis, mem('k', 'Kızı', kidGirl, 'f', true)], myId: 'k');
    expect(GenderGate.waiting.value, isFalse);
    GenderGate.update(isReis: false, members: [kiz], myId: 'k'); // tek kişi: beklemez
    expect(GenderGate.waiting.value, isFalse);
    GenderGate.clear();
    expect(GenderGate.active, isFalse);
  });

  test('Seçim simgeleri yalnız cinsiyetli; nötr simge yok', () {
    expect(iconsForGender('f'), containsAll(['🧕', kidGirl, kidGirlScarf, girlScarf]));
    expect(iconsForGender('m'), containsAll(['🧔', kidBoy, '👦']));
    for (final ic in ['🏡', '👤', '👥', '🌟', '🕌']) {
      expect(iconsForGender('f').contains(ic) || iconsForGender('m').contains(ic), isFalse, reason: ic);
    }
    expect(iconsForGender('f').any((ic) => genderOfIcon(ic) != 'f'), isFalse);
  });

  test('Kadında Cuma Sadığı rozeti yok, erkekte var', () {
    final now = DateTime(2026, 12, 2);
    bool hasFriday(bool female) => KarneBadges({}, now: now, female: female).all().any((b) => b.id == 'friday');
    expect(hasFriday(false), isTrue);
    expect(hasFriday(true), isFalse);
  });
}
