import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app_notifications/models/azkar/azkar_reminder_settings.dart';
import 'package:mobile_app_notifications/src/azkar_reminders.dart';
import 'package:mobile_app_notifications/src/ios_scheduler.dart';
import 'package:mobile_app_notifications/prayer_services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/ios_schedule_harness.dart';

/// Azkar reminders share iOS's 64 slots with prayer (mawaqit/mobile-app#3276).
/// These run the real iOS pass with the golden scenarios and 1–4 presets on.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final harness = IosScheduleHarness();
  setUp(harness.setUp);
  tearDown(harness.tearDown);

  Future<void> saveAzkar(Iterable<AzkarReminderPreset> on,
      {String? raw}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AzkarReminderSettings.prefsKey,
      raw ??
          jsonEncode(AzkarReminderSettings(
            enabled: true,
            mosqueUuid: testMosqueUuid,
            presets: {
              for (final p in AzkarReminderPreset.values)
                p: AzkarReminderSetting(
                  enabled: on.contains(p),
                  mode: AzkarReminderSetting.defaultFor(p).mode,
                  time: p.defaultTime,
                ),
            },
          ).toJson()),
    );
  }

  bool isAzkar(Map<String, Object?> e) =>
      (e['id'] as int) > kAzkarReminderIdBase &&
      (e['id'] as int) < kAzkarReminderIdBase + 100;
  bool isWarning(Map<String, Object?> e) => e['id'] == kRunOutWarningId;
  bool isPrayer(Map<String, Object?> e) => !isAzkar(e) && !isWarning(e);

  test('prayer budget: today with no Azkar, less one per reminder and warning',
      () {
    expect(iosPrayerCapFor(0), 63);
    expect(iosPrayerCapFor(1), 61);
    expect(iosPrayerCapFor(4), 58);
    expect(kMaxAzkarSlotsIOS, 5);
  });

  for (final scenario in iosScenarios) {
    for (var n = 1; n <= AzkarReminderPreset.values.length; n++) {
      test('${scenario.name} + $n preset(s): total ≤ 63, prayer first',
          () async {
        scenario.applyTo(harness);
        final on = AzkarReminderPreset.values.take(n).toList();
        await saveAzkar(on);
        await harness.run(scenario.now, scheduleIOS);

        final all = harness.scheduled;
        final prayer = all.where(isPrayer).toList();
        final azkar = all.where(isAzkar).toList();
        final warning = all.where(isWarning).toList();

        expect(all.length, lessThanOrEqualTo(63),
            reason: 'one slot stays free for CarPlay');
        expect(prayer.length, lessThanOrEqualTo(iosPrayerCapFor(n)));
        expect(azkar, hasLength(n));
        expect(warning.length, prayer.isEmpty ? 0 : lessThanOrEqualTo(1));

        // Order: prayer, then Azkar, then the warning.
        final firstAzkar = all.indexWhere(isAzkar);
        expect(all.take(firstAzkar).every(isPrayer), isTrue);

        // Prayer is the golden list, cut at the smaller budget: same calls,
        // only fewer of them at the end.
        final golden = (jsonDecode(
                File('test/goldens/ios_schedule/${scenario.name}.json')
                    .readAsStringSync()) as List)
            .cast<Map<String, Object?>>()
            .where((e) => e['call'] == 'zonedSchedule')
            .toList();
        expect(jsonEncode(prayer),
            jsonEncode(golden.take(prayer.length).toList()));
        if (golden.isNotEmpty) {
          expect(
              prayer.length,
              greaterThanOrEqualTo(
                  golden.length.clamp(0, iosPrayerCapFor(n) - 1)),
              reason: 'at most one prayer slot lost to a pre-adhan pair');
        }

        for (final e in azkar) {
          final ios = e['platformSpecifics'] as Map;
          expect(ios['interruptionLevel'], 1, reason: 'active, never critical');
          expect(e['matchDateTimeComponents'], isNotNull,
              reason: 'one repeating notification per preset');
          expect(azkarSetIdFromPayload(e['payload'] as String?), isNotNull);
        }
      });
    }
  }

  test('AlarmKit full adhan is still handed off with Azkar on', () async {
    final scenario =
        iosScenarios.firstWhere((s) => s.name == 'full_adhan_ios26_authorized');
    scenario.applyTo(harness);
    await saveAzkar(AzkarReminderPreset.values);
    await harness.run(scenario.now, scheduleIOS);
    final handoff =
        harness.events.where((e) => e['call'] == 'scheduleFullAdhan').single;
    expect((handoff['prayers'] as List), isNotEmpty);
  });

  test('broken Azkar data: prayer exactly as the golden', () async {
    final scenario =
        iosScenarios.firstWhere((s) => s.name == 'five_plus_shuruq');
    scenario.applyTo(harness);
    await saveAzkar(const [], raw: '{not json');
    await harness.run(scenario.now, scheduleIOS);
    expect(
        '${harness.toJson()}\n',
        File('test/goldens/ios_schedule/five_plus_shuruq.json')
            .readAsStringSync());
  });

  test('iOS refusing Azkar notifications does not touch prayer', () async {
    final scenario =
        iosScenarios.firstWhere((s) => s.name == 'five_adhan_only');
    scenario.applyTo(harness);
    await saveAzkar(AzkarReminderPreset.values);
    harness.failZonedSchedule = (id) => id >= kAzkarReminderIdBase;
    await harness.run(scenario.now, scheduleIOS);
    expect(harness.scheduled.where(isPrayer), hasLength(iosPrayerCapFor(4)));
    expect(harness.scheduled.where((e) => !isPrayer(e)), isEmpty);
  });

  test('Azkar reminders still go with no prayer notifications on', () async {
    iosScenarios
        .firstWhere((s) => s.name == 'nothing_enabled')
        .applyTo(harness);
    await saveAzkar([AzkarReminderPreset.beforeSleep]);
    await harness.run(DateTime(2027, 2, 15, 10), scheduleIOS);
    expect(harness.scheduled.map((e) => e['id']),
        [azkarReminderId(AzkarReminderPreset.beforeSleep)]);
  });

  test('morning follows the mosque: after the latest Fajr of 14 days',
      () async {
    final scenario = iosScenarios.firstWhere((s) => s.name == 'fajr_only');
    scenario.applyTo(harness);
    await saveAzkar([AzkarReminderPreset.morning]);
    late List<AzkarReminderSlot> slots;
    await harness.run(scenario.now, () async {
      slots = await loadAzkarReminderSlots();
    });
    final service = PrayerService();
    final mosque = (await service.storedMosque(testMosqueUuid))!;
    final fajrs = [
      for (var d = 0; d < kAzkarAfterPrayerWindowDays; d++)
        service.prayerTimeOn(
            mosque,
            0,
            DateTime(
                scenario.now.year, scenario.now.month, scenario.now.day + d))!,
    ];
    final slot = slots.single;
    final minutes = slot.hour * 60 + slot.minute;
    expect(slot.followsPrayer, isTrue);
    for (final fajr in fajrs) {
      expect(minutes, greaterThanOrEqualTo(fajr.hour * 60 + fajr.minute + 15));
    }
    expect(fajrs.any((f) => f.hour * 60 + f.minute + 15 == minutes), isTrue,
        reason: 'exactly the latest Fajr + 15, no later');
  });
}
