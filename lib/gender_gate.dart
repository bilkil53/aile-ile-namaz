import 'package:flutter/foundation.dart' show ValueNotifier;

import 'models.dart';

/// Açılış kapısı (kullanıcı kararı, 9-10 Ara 2026): ailede cinsiyet ve simge reisin açık teyidiyle geçerli.
/// - Reis: teyitsiz üye (kendisi dahil) varsa diğer sekmelere geçemez; Aile sekmesinde tamamlar ([pending]).
/// - Üye: kendi kaydı teyitsizse reisi bekler; Aile sekmesinde kalır ([waiting]).
/// Ayarlar (çıkış, hesap silme) açık kalır. Aile durumu okunamazsa (çevrimdışı) kapı kapanır: kimse kilitlenmez.
abstract final class GenderGate {
  /// Teyidi eksik üye sayısı (yalnız reiste; diğerlerinde 0).
  static final pending = ValueNotifier<int>(0);

  /// Bu kişi (reis değil) reisin teyidini bekliyor.
  static final waiting = ValueNotifier<bool>(false);

  static bool get active => pending.value > 0 || waiting.value;

  static void update({required bool isReis, required List<Member> members, String? myId}) {
    pending.value = isReis ? membersNeedingGender(members).length : 0;
    final me = members.where((m) => m.userId == myId).firstOrNull;
    waiting.value = !isReis && members.length > 1 && me != null && !memberGenderOk(me);
  }

  static void clear() {
    pending.value = 0;
    waiting.value = false;
  }
}
