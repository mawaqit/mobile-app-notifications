import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app_notifications/models/azkar/azkar_reminder_settings.dart';
import 'package:mobile_app_notifications/src/azkar_reminders.dart';
import 'package:timezone/data/latest_all.dart' as tzl;
import 'package:timezone/timezone.dart' as tz;

AzkarReminderSettings settings({
  bool enabled = true,
  Map<AzkarReminderPreset, AzkarReminderSetting> overrides = const {},
  Set<AzkarReminderPreset> on = const {},
}) =>
    AzkarReminderSettings(
      enabled: enabled,
      mosqueUuid: 'm',
      presets: {
        for (final p in AzkarReminderPreset.values)
          p: overrides[p] ??
              AzkarReminderSetting(
                enabled: on.contains(p),
                mode: AzkarReminderSetting.defaultFor(p).mode,
                time: p.defaultTime,
              ),
      },
    );

void main() {
  final now = DateTime(2027, 2, 15, 10, 0);

  group('settings', () {
    test('missing or broken data reads as off', () {
      for (final json in [
        null,
        'x',
        3,
        [],
        {'enabled': 'yes'}
      ]) {
        expect(AzkarReminderSettings.fromJson(json).activePresets, isEmpty,
            reason: '$json');
      }
    });

    test('round trip keeps every preset', () {
      final original = settings(on: {
        AzkarReminderPreset.morning,
        AzkarReminderPreset.fridaySalawat,
      }, overrides: {
        AzkarReminderPreset.beforeSleep: const AzkarReminderSetting(
            enabled: true, mode: AzkarReminderMode.fixedTime, time: '23:15'),
      });
      final copy = AzkarReminderSettings.fromJson(original.toJson());
      expect(copy.toJson(), original.toJson());
      expect(copy.activePresets, [
        AzkarReminderPreset.morning,
        AzkarReminderPreset.beforeSleep,
        AzkarReminderPreset.fridaySalawat,
      ]);
    });

    test('master switch off means no reminders', () {
      final s =
          settings(enabled: false, on: AzkarReminderPreset.values.toSet());
      expect(s.activePresets, isEmpty);
    });

    test('a bad time falls back to the default; set-time presets stay set-time',
        () {
      final s = AzkarReminderSettings.fromJson(const {
        'enabled': true,
        'presets': {
          'beforeSleep': {
            'enabled': true,
            'mode': 'afterPrayer',
            'time': '25:99'
          },
        },
      });
      final sleep = s.presets[AzkarReminderPreset.beforeSleep]!;
      expect(sleep.time, '22:30');
      expect(sleep.mode, AzkarReminderMode.fixedTime);
    });
  });

  group('times', () {
    // Fajr moves from 05:00 to 05:13 over the window, Asr stays 16:00.
    DateTime? lookup(int index, DateTime day) {
      final d = day.difference(DateTime(2027, 2, 15)).inDays;
      return switch (index) {
        0 => DateTime(day.year, day.month, day.day, 5, d),
        3 => DateTime(day.year, day.month, day.day, 16, 0),
        _ => null,
      };
    }

    test('after-prayer: latest time in 14 days plus 15 minutes', () {
      final slots = resolveAzkarReminders(
        settings(
            on: {AzkarReminderPreset.morning, AzkarReminderPreset.evening}),
        now: now,
        prayerTimeOn: lookup,
      );
      expect(slots.map((s) => '$s'), [
        'morning 05:28 (after prayer)', // 05:13 + 15
        'evening 16:15 (after prayer)',
      ]);
    });

    test('no mosque: after-prayer presets use their set time', () {
      final slots = resolveAzkarReminders(
        settings(
            on: {AzkarReminderPreset.morning, AzkarReminderPreset.evening}),
        now: now,
      );
      expect(slots.map((s) => '$s'), ['morning 07:00', 'evening 17:00']);
    });

    test('a set time is used as is; Friday is weekly', () {
      final slots = resolveAzkarReminders(
        settings(
          on: {AzkarReminderPreset.fridaySalawat},
          overrides: {
            AzkarReminderPreset.morning: const AzkarReminderSetting(
                enabled: true,
                mode: AzkarReminderMode.fixedTime,
                time: '06:45'),
          },
        ),
        now: now,
        prayerTimeOn: lookup,
      );
      expect(slots.map((s) => '$s'),
          ['morning 06:45', 'fridaySalawat 10:00 weekday 5']);
    });

    test('a result past midnight falls back to the set time', () {
      expect(
          afterPrayerMinutes(
              5, now, (_, d) => DateTime(d.year, d.month, d.day, 23, 50)),
          isNull);
    });

    test('no times at all gives null', () {
      expect(afterPrayerMinutes(0, now, (_, __) => null), isNull);
    });
  });

  group('ids and payloads', () {
    test('Azkar and warning ids never meet a prayer id (10 years)', () {
      final azkarIds = {
        for (final p in AzkarReminderPreset.values) azkarReminderId(p),
        kRunOutWarningId,
      };
      expect(azkarIds, hasLength(AzkarReminderPreset.values.length + 1));
      var maxPrayerId = 0;
      for (var index = 0; index <= 6; index++) {
        for (var day = DateTime(2026, 1, 1);
            day.isBefore(DateTime(2036, 1, 1));
            day = day.add(const Duration(days: 1))) {
          // Same formula as prayer_services.dart.
          final id = (index * 1000000) +
              ((day.year % 100) * 10000) +
              (day.day * 100) +
              day.month;
          for (final prayerId in [id, id + 100000]) {
            expect(azkarIds.contains(prayerId), isFalse);
            if (prayerId > maxPrayerId) maxPrayerId = prayerId;
          }
        }
      }
      expect(maxPrayerId, lessThan(kAzkarReminderIdBase));
      expect(kRunOutWarningId, lessThan(1 << 31));
    });

    test('only azkar payloads open a set', () {
      expect(azkarSetIdFromPayload(azkarPayload(27)), 27);
      expect(azkarSetIdFromPayload('scheudle date: x , sound id: y'), isNull);
      expect(azkarSetIdFromPayload(kRunOutWarningPayload), isNull);
      expect(azkarSetIdFromPayload(null), isNull);
      expect(azkarSetIdFromPayload('azkar:'), isNull);
    });
  });

  group('warning time', () {
    test('a day before the last prayer notification', () {
      expect(runOutWarningTime(DateTime(2027, 2, 20, 13, 5), now),
          DateTime(2027, 2, 19, 13, 5));
    });

    test('moved into 09:00–21:00', () {
      expect(runOutWarningTime(DateTime(2027, 2, 20, 5, 0), now),
          DateTime(2027, 2, 19, 9, 0));
      expect(runOutWarningTime(DateTime(2027, 2, 20, 23, 0), now),
          DateTime(2027, 2, 19, 21, 0));
    });

    test('none when it is already past', () {
      expect(runOutWarningTime(DateTime(2027, 2, 16, 8, 0), now), isNull);
    });
  });

  group('first occurrence', () {
    setUpAll(tzl.initializeTimeZones);

    test('today when still ahead, else tomorrow', () {
      final paris = tz.getLocation('Europe/Paris');
      AzkarReminderSlot slot(int h, int m) => AzkarReminderSlot(
          preset: AzkarReminderPreset.beforeSleep,
          hour: h,
          minute: m,
          followsPrayer: false);
      final at = DateTime.utc(2027, 2, 15, 9, 0); // 10:00 in Paris
      expect(firstOccurrence(slot(22, 30), paris, at).toString(),
          startsWith('2027-02-15 22:30'));
      expect(firstOccurrence(slot(9, 0), paris, at).toString(),
          startsWith('2027-02-16 09:00'));
    });

    test('weekly lands on the next Friday', () {
      final paris = tz.getLocation('Europe/Paris');
      const slot = AzkarReminderSlot(
          preset: AzkarReminderPreset.fridaySalawat,
          hour: 10,
          minute: 0,
          followsPrayer: false);
      // Monday 15 Feb 2027 → Friday 19 Feb.
      final first = firstOccurrence(slot, paris, DateTime.utc(2027, 2, 15, 9));
      expect(first.weekday, DateTime.friday);
      expect(first.toString(), startsWith('2027-02-19 10:00'));
    });
  });
}
