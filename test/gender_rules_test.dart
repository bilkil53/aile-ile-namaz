import 'package:aile_ile_namaz/karne_badges.dart';
import 'package:aile_ile_namaz/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// Cinsiyet kuralları: "Aile Reisi" ünvanı cinsiyet belirtmez; kadında Cuma rozeti yoktur.
void main() {
  test('Aile Reisi ünvanı ve 🏡 simgesi erkek sayılmaz', () {
    expect(canBeExcused('Aile Reisi', '🏡'), isTrue); // cinsiyet bilinmiyor
    expect(canBeExcused('Aile Reisi', '🏡', 'f'), isTrue);
    expect(canBeExcused('Aile Reisi', '🏡', 'm'), isFalse);
    expect(genderOfIcon('🏡'), isNull);
    expect(canBeExcused('Baba', '🧔'), isFalse);
  });

  test('Kadında Cuma Sadığı rozeti yok, erkekte var', () {
    final now = DateTime(2026, 12, 2);
    bool hasFriday(bool female) => KarneBadges({}, now: now, female: female).all().any((b) => b.id == 'friday');
    expect(hasFriday(false), isTrue);
    expect(hasFriday(true), isFalse);
  });
}
