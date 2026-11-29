import 'package:aile_ile_namaz/widgets/qibla_card.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const still = [120.0, 120.5, 119.5, 120.2, 119.8];

  test('normal alan, sabit ölçüm, kalibrasyon yüksek: sorun yok', () {
    expect(compassIssue(field: 45, recent: still, accuracy: 3), CompassIssue.none);
    expect(compassIssue(field: 45, recent: still, accuracy: 2), CompassIssue.none);
  });

  test('kalibrasyon durumu bilinmiyorsa yalnız alan ve kararlılığa bakılır', () {
    expect(compassIssue(field: 45, recent: still), CompassIssue.none);
    expect(compassIssue(field: 45, recent: still, accuracy: -1), CompassIssue.none);
  });

  test('alan gücü Dünya aralığı dışında: parazit', () {
    expect(compassIssue(field: 90, recent: still, accuracy: 3), CompassIssue.interference);
    expect(compassIssue(field: 10, recent: still, accuracy: 3), CompassIssue.interference);
  });

  test('Android kalibrasyonu düşük ya da güvenilmez: kalibre değil', () {
    expect(compassIssue(field: 45, recent: still, accuracy: 1), CompassIssue.uncalibrated);
    expect(compassIssue(field: 45, recent: still, accuracy: 0), CompassIssue.uncalibrated);
  });

  test('telefon dik tutulunca: düz tut (diğer kontrollerden önce)', () {
    expect(compassIssue(field: 90, recent: still, accuracy: 0, tilt: 75), CompassIssue.tilted);
    expect(compassIssue(field: 45, recent: still, accuracy: 3, tilt: 40), CompassIssue.none);
  });

  test('dağınık ölçüm: kararsız', () {
    expect(compassIssue(field: 45, recent: const [100, 120, 140, 110, 130], accuracy: 3), CompassIssue.unstable);
  });

  test('359° ile 1° arası sabit ölçüm kararsız sayılmaz', () {
    expect(compassIssue(field: 45, recent: const [359, 0, 1, 359.5, 0.5], accuracy: 3), CompassIssue.none);
  });

  test('yayılım: aynı yönler 0, 0° geçişinde bozulmaz', () {
    expect(headingSpread(const [50, 50, 50]), closeTo(0, 0.01));
    expect(headingSpread(const [358, 2]), closeTo(2, 0.1));
  });
}
