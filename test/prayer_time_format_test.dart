import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app_notifications/models/prayers/prayer_time_format.dart';

void main() {
  group('PrayerTimeFormat', () {
    final formatter = PrayerTimeFormat();

    test('formats midnight hour (00:xx) as 12:xx AM in 12-hour format', () {
      expect(formatter.formatHour('00:00'), equals('12:00'));
      expect(formatter.formatHour('00:15'), equals('12:15'));
      expect(
        formatter.getFormattedPrayerTime(
          prayerTime: '00:15',
          timeFormat: false,
          selectedLanguage: 'en',
        ),
        equals('12:15 AM'),
      );
      expect(
        formatter.getFormattedPrayerTime(
          prayerTime: '00:15',
          timeFormat: false,
          selectedLanguage: 'ar',
        ),
        equals('12:15 ص'),
      );
    });

    test('formats noon, morning, and evening hours in 12-hour format', () {
      expect(formatter.formatHour('05:05'), equals('5:05'));
      expect(formatter.formatHour('12:00'), equals('12:00'));
      expect(formatter.formatHour('12:30'), equals('12:30'));
      expect(formatter.formatHour('13:45'), equals('1:45'));
      expect(formatter.formatHour('23:59'), equals('11:59'));
    });

    test('returns empty string for null input', () {
      expect(formatter.formatHour(null), equals(''));
    });
  });
}
