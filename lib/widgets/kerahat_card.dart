import 'package:flutter/material.dart';

import '../lang.dart';
import '../prayer_times.dart';
import '../theme.dart';

const _red = Color(0xFFF28B82); // hiçbir namaz kılınmaz
const _yellow = Color(0xFFFFE066); // sabah sünneti hariç nafile kılınmaz
const _teal = Color(0xFF80CBC4); // ikindi sonrası nafile kılınmaz
const _green = Color(0xFF81C784); // serbest

/// Kerahat vakitlerini günün akışı içinde, yukarıdan aşağı bir zaman çizelgesi olarak gösteren
/// açılır/kapanır kart (29 Kasım 2026, kullanıcı seçimi; eski çarkın yerine). Her satır kendi açıklamasını taşır; ayrı
/// renk açıklaması gerekmez. O an içinde bulunulan aralık "Şimdi" ile işaretlenir.
class KerahatCard extends StatefulWidget {
  final DayTimes day;

  /// Testte sabit saat vermek için; boşsa şu an.
  final DateTime? now;
  const KerahatCard({super.key, required this.day, this.now});

  @override
  State<KerahatCard> createState() => _KerahatCardState();
}

/// Çizelgede bir satır: ya vakit girişi (nokta) ya da iki saat arasındaki aralık (renkli şerit).
class _Row {
  final String title;
  final String? detail;
  final String start;
  final String? end;
  final Color? color;
  final int? minutes;
  const _Row.vakit(this.title, this.start)
      : detail = null,
        end = null,
        color = null,
        minutes = null;
  const _Row.span(this.title, this.detail, this.start, this.end, this.color, [this.minutes]);
  bool get isSpan => end != null;
}

class _KerahatCardState extends State<KerahatCard> {
  bool _open = false;

  // Açık kart kıble pusulası boyunda kalır: imsaktan öğleye kadarı sığar, gerisi kart içinde kaydırılır.
  final _scroll = ScrollController();
  final _listKey = GlobalKey();
  final _ogleKey = GlobalKey();
  double? _viewport;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Görünen yüksekliği öğle satırının altına göre ayarlar (yazı boyu ve dil değişse de öğle sığar);
  /// alttan bir sonraki satırın ucu görünür ki kaydırılabildiği belli olsun.
  void _fit() {
    final o = _ogleKey.currentContext?.findRenderObject() as RenderBox?;
    final c = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (o == null || c == null || !o.hasSize) return;
    final h = o.localToGlobal(Offset(0, o.size.height), ancestor: c).dy + 14 + 28;
    if (_viewport != h) setState(() => _viewport = h);
  }

  List<_Row> _rows(DayTimes d) {
    final w = PrayerTimesService.kerahatWindows(d);
    int dur(String a, String b) => d.at(b).difference(d.at(a)).inMinutes;
    // İstiva penceresi çarktaki gibi en az 20 dk gösterilir (kaynaklardaki alt sınır).
    final istivaStart = dur(w[1].start, d.ogle) >= 20
        ? w[1].start
        : _hhmm(d.at(d.ogle).subtract(const Duration(minutes: 20)));
    final none = t('Hiçbir namaz kılınmaz', 'No prayer at all');
    final free = t('Serbest', 'Unrestricted');
    final ogle = d.date.weekday == DateTime.friday
        ? t('Cuma Vakti', "Jumu'ah")
        : t('Öğle Vakti', 'Dhuhr');
    return [
      _Row.vakit(t('İmsak Vakti', 'Imsak'), d.imsak),
      _Row.span(t('Sabah sünneti hariç nafile kılınmaz', 'No voluntary prayer except the dawn sunnah'),
          t('Sabah sünneti ve sabah farzı kılınır; başka nafile namaz kılınmaz',
              'The dawn sunnah and dawn obligatory prayer may be prayed; no other voluntary prayer'),
          d.imsak, d.gunes, _yellow),
      _Row.vakit(t('Güneş Doğuşu', 'Sunrise'), d.gunes),
      _Row.span(w[0].name, none, w[0].start, w[0].end, _red, dur(w[0].start, w[0].end)),
      _Row.span(free, null, w[0].end, istivaStart, _green),
      _Row.span(w[1].name, none, istivaStart, d.ogle, _red, dur(istivaStart, d.ogle)),
      _Row.vakit(ogle, d.ogle),
      _Row.span(free, null, d.ogle, d.ikindi, _green),
      _Row.vakit(t('İkindi Vakti', 'Asr'), d.ikindi),
      _Row.span(t('İkindi sonrası nafile kılınmaz', 'No voluntary prayer after Asr'),
          t('Farz ve kaza serbest',
              'Obligatory and makeup prayers are fine'), d.ikindi, w[2].start, _teal),
      _Row.span(w[2].name, none, w[2].start, w[2].end, _red, dur(w[2].start, w[2].end)),
      _Row.vakit(t('Akşam Vakti', 'Maghrib'), d.aksam),
      _Row.span(free, null, d.aksam, d.yatsi, _green),
      _Row.vakit(t('Yatsı Vakti', 'Isha'), d.yatsi),
    ];
  }

  static String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final day = widget.day;
    final now = widget.now ?? DateTime.now();
    final rows = _rows(day);
    if (_open) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fit();
      });
    }

    return Material(
      textStyle: const TextStyle(color: AppColors.onCard),
      color: AppColors.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.watch_later_outlined, color: AppColors.onCard),
            title: Text(t('Kerahat Vakti', 'Prohibited Prayer Times'),
                style: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.onCard)),
            subtitle: Text(t('Kılınmaması gereken 3 vakit', '3 times when prayer is avoided'),
                style: const TextStyle(color: AppColors.onCardMuted)),
            trailing: Icon(_open ? Icons.expand_less : Icons.expand_more, color: AppColors.onCard),
            onTap: () => setState(() {
              _open = !_open;
              _viewport = null;
            }),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                children: [
                  Container(
                    width: double.infinity,
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                        color: AppColors.white, borderRadius: BorderRadius.circular(16)),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: _viewport ?? 400),
                      child: Scrollbar(
                        controller: _scroll,
                        thumbVisibility: true,
                        child: SingleChildScrollView(
                          controller: _scroll,
                          padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
                          child: Column(
                            key: _listKey,
                            children: [
                              for (var i = 0; i < rows.length; i++)
                                KeyedSubtree(
                                  key: !rows[i].isSpan && rows[i].start == day.ogle ? _ogleKey : null,
                                  child: _buildRow(rows[i], day, now, last: i == rows.length - 1),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    t('Süreler yaklaşıktır; kaynaklara göre değişir.',
                        'Durations are approximate and vary by source.'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 12, fontStyle: FontStyle.italic, color: AppColors.onCardFaint),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildRow(_Row r, DayTimes day, DateTime now, {required bool last}) {
    if (!r.isSpan) {
      return Padding(
        padding: EdgeInsets.only(top: 2, bottom: last ? 0 : 2),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: Center(
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: AppColors.emerald,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.emeraldContainer, width: 3),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(r.title,
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
            ),
            Text(r.start,
                style: const TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.emerald)),
          ],
        ),
      );
    }

    final restricted = r.color != _green;
    final inside = !now.isBefore(day.at(r.start)) && now.isBefore(day.at(r.end!));
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 28,
            child: Center(
              child: Container(
                width: 8,
                decoration: BoxDecoration(color: r.color, borderRadius: BorderRadius.circular(4)),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: EdgeInsets.symmetric(horizontal: 10, vertical: restricted ? 8 : 4),
              decoration: restricted
                  ? BoxDecoration(
                      color: r.color!.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(10),
                      border: inside ? Border.all(color: AppColors.textPrimary, width: 2) : null,
                    )
                  : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(r.title,
                            style: TextStyle(
                                fontSize: restricted ? 15 : 14,
                                fontWeight: restricted ? FontWeight.w700 : FontWeight.w500,
                                color: restricted ? AppColors.textPrimary : AppColors.textSecondary)),
                      ),
                      if (r.minutes != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: Text('${r.minutes} ${t('dk', 'min')}',
                            style: const TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.textPrimary)),
                        ),
                      if (inside)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                              color: AppColors.textPrimary, borderRadius: BorderRadius.circular(10)),
                          child: Text(t('Şimdi', 'Now'),
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.white)),
                        ),
                    ],
                  ),
                  if (restricted) ...[
                    const SizedBox(height: 2),
                    Text('${r.start} – ${r.end}${r.detail != null ? '\n${r.detail}' : ''}',
                        style: const TextStyle(fontSize: 13.5, color: AppColors.textSecondary)),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
