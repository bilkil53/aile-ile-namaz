import 'dart:async';

import 'package:flutter/material.dart';

import '../lang.dart';
import '../theme.dart';

/// Cinsiyet seçiminin ikinci teyidi (kullanıcının önerisi ve kararı, 12 Ara 2026; son kural geçiş 86). Seçim bir kez
/// yapılır ve kilitlenir; kişi değiştiremez. Aileye ilk katılınca reis bir kez görür ve onaylar ya da düzeltir, sonra
/// kimse değiştiremez (aileden ayrılınca da açılmaz). Değişiklik yalnız destek e-postasıyla.
/// "Evet" düğmesi 3 sn sonra açılır (yanlışlıkla dokunma olmasın). [whose]: reis bir üye için seçiyorsa üyenin adı.
/// Dönüş: onaylandı mı.
Future<bool> confirmGenderLock(BuildContext context, String gender, {String? whose, bool solo = false}) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _GenderLockDialog(gender: gender, whose: whose, solo: solo),
    ) ??
    false;

/// Kilitli cinsiyetin salt okunur satırı (pencerelerde seçim yerine).
Widget lockedGenderRow(String gender) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        const Icon(Icons.lock_outline, size: 16, color: AppColors.textSecondary),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
              '${genderLabel(gender)} · ${t('değiştirilemez', 'cannot be changed')}',
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
      ]),
    );

String genderLabel(String g) => g == 'f' ? t('Kadın', 'Female') : t('Erkek', 'Male');

class _GenderLockDialog extends StatefulWidget {
  final String gender;
  final String? whose;
  final bool solo;
  const _GenderLockDialog({required this.gender, this.whose, this.solo = false});

  @override
  State<_GenderLockDialog> createState() => _GenderLockDialogState();
}

class _GenderLockDialogState extends State<_GenderLockDialog> {
  int _left = 3;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (tm) {
      if (!mounted) return;
      setState(() => _left--);
      if (_left <= 0) tm.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final g = genderLabel(widget.gender);
    final w = widget.whose;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      icon: const Icon(Icons.lock_outline, color: AppColors.emerald, size: 32),
      title: Text(t('Emin misin?', 'Are you sure?'), style: const TextStyle(fontSize: 17)),
      content: Text(widget.solo
          ? t('Cinsiyetini "$g" olarak seçtin. Hesabına kaydedilir ve sonradan değiştirilemez; yanlışsa yalnız destek e-postasıyla düzeltilir. Bir aileye ilk katıldığında aile reisi bir kez onaylar.',
              'You chose "$g" as your gender. It is saved to your account and cannot be changed later; if it is wrong, it can only be corrected by emailing support. When you first join a family, the head of family confirms it once.')
          : w == null
          ? t('Cinsiyetini "$g" olarak seçtin. Bu seçim sonradan değiştirilemez. Yanlışsa değişiklik yalnız destek e-postasıyla yapılabilir.',
              'You chose "$g" as your gender. This cannot be changed later. If it is wrong, it can only be changed by emailing support.')
          : t('$w için "$g" seçtin. Onaydan sonra kimse değiştiremez. Yanlışsa değişiklik yalnız destek e-postasıyla yapılabilir.',
              'You chose "$g" for $w. After you confirm, nobody can change it. If it is wrong, it can only be changed by emailing support.')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t('Geri dön', 'Go back'))),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.emerald),
          onPressed: _left > 0 ? null : () => Navigator.pop(context, true),
          child: Text(_left > 0 ? t('Evet, $g ($_left)', 'Yes, $g ($_left)') : t('Evet, $g', 'Yes, $g')),
        ),
      ],
    );
  }
}
