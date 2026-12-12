import 'package:flutter/material.dart';

import '../lang.dart';
import '../member_icon.dart';
import '../models.dart';
import '../theme.dart';
import 'gender_lock_confirm.dart';

/// Bireysel modda kişinin kendi cinsiyeti, iki teyitle (kullanıcı kararı, 9 Ara 2026): önce cinsiyet açıkça seçilir,
/// sonra o cinsiyete uygun simge. İkisi seçilmeden kaydedilmez. [mandatory] iken kapatılamaz (açılışta: uygulama
/// cinsiyet teyit edilmeden devam etmez). Dönüş: (cinsiyet, simge); kapatılırsa null. Cinsiyet hesaba (sunucuya)
/// kaydedilir; aileye katılınca reis onaylar ve kilitlenir (geçiş 84). Kaydet'ten sonra ikinci teyit sorulur.
class GenderConfirmDialog extends StatefulWidget {
  final bool mandatory;
  const GenderConfirmDialog({super.key, required this.mandatory});

  static Future<(String, String)?> show(BuildContext context, {required bool mandatory}) => showDialog<(String, String)>(
        context: context,
        barrierDismissible: !mandatory,
        builder: (_) => GenderConfirmDialog(mandatory: mandatory),
      );

  @override
  State<GenderConfirmDialog> createState() => _GenderConfirmDialogState();
}

class _GenderConfirmDialogState extends State<GenderConfirmDialog> {
  String? _gender; // önceden seçili gelmez: açıkça seçilir
  String? _icon;

  @override
  Widget build(BuildContext context) {
    final g = _gender;
    final ok = g != null && _icon != null && genderOfIcon(_icon!) == g;
    return PopScope(
      canPop: !widget.mandatory,
      child: AlertDialog(
        scrollable: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        icon: const Icon(Icons.person_outline, color: AppColors.emerald, size: 32),
        title: Text(t('Cinsiyetin', 'Your gender'), style: const TextStyle(fontSize: 17)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t('Kadınlar için "Muaf" seçeneği açılır. Cinsiyetin hesabına kaydedilir ve sonradan değiştirilemez.',
              'The "Excused" option is available for women. Your gender is saved to your account and cannot be changed later.')),
          const SizedBox(height: 12),
          Text(t('1. Cinsiyetin', '1. Your gender'), style: const TextStyle(fontWeight: FontWeight.bold)),
          Wrap(spacing: 6, children: [
            for (final x in const ['f', 'm'])
              ChoiceChip(
                label: Text(x == 'f' ? t('Kadın', 'Female') : t('Erkek', 'Male')),
                selected: g == x,
                onSelected: (_) => setState(() {
                  _gender = x;
                  if (_icon != null && genderOfIcon(_icon!) != x) _icon = null;
                }),
              ),
          ]),
          if (g != null) ...[
            const SizedBox(height: 12),
            Text(t('2. Simgen (teyit için)', '2. Your icon (to confirm)'), style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Wrap(spacing: 5, runSpacing: 5, children: [
              for (final ic in iconsForGender(g))
                GestureDetector(
                  onTap: () => setState(() => _icon = ic),
                  child: Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _icon == ic ? AppColors.emeraldContainer : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: _icon == ic ? AppColors.emerald : AppColors.cardBorder, width: 1.5),
                    ),
                    child: MemberIcon(ic, size: 22),
                  ),
                ),
            ]),
          ],
        ]),
        actions: [
          if (!widget.mandatory) TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Vazgeç', 'Cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.emerald),
            onPressed: ok
                ? () async {
                    if (!await confirmGenderLock(context, g, solo: true)) return;
                    if (context.mounted) Navigator.pop(context, (g, _icon!));
                  }
                : null,
            child: Text(t('Kaydet', 'Save')),
          ),
        ],
      ),
    );
  }
}
