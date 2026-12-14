import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:mawaqit_core_logger/mawaqit_core_logger.dart';
import 'package:timezone/data/latest_all.dart' as tzl;
import 'package:timezone/timezone.dart' as tz;

import '../helpers/azkar_reminder_strings.dart';
import '../models/azkar/azkar_reminder_settings.dart';
import '../prayer_services.dart';
import 'notification_plugin.dart';

/// Notification ids. Prayer ids end below 7,200,000
/// (`prayer_services.dart`), so these never meet them.
const int kAzkarReminderIdBase = 910000000;
const int kRunOutWarningId = 920000000;

/// Minutes after the prayer an after-prayer preset rings, at the earliest.
const int kAzkarMinutesAfterPrayer = 15;

/// How many days ahead an after-prayer preset looks for the latest prayer
/// time, so its single repeating notification always lands after the prayer.
const int kAzkarAfterPrayerWindowDays = 14;

/// Most iOS notification slots Azkar reminders may use: one per preset plus
/// the run-out warning.
final int kMaxAzkarSlotsIOS = AzkarReminderPreset.values.length + 1;

const String _azkarPayloadPrefix = 'azkar:';
const String kRunOutWarningPayload = 'prayer_run_out_warning';
const String kAzkarAndroidChannelId = 'azkar_reminders';

int azkarReminderId(AzkarReminderPreset preset) =>
    kAzkarReminderIdBase + preset.slot;

String azkarPayload(int azkarSetId) => '$_azkarPayloadPrefix$azkarSetId';

/// The Azkar set a notification tap should open, or null when the tap was on
/// any other notification (prayer taps keep just opening the app).
int? azkarSetIdFromPayload(String? payload) {
  if (payload == null || !payload.startsWith(_azkarPayloadPrefix)) return null;
  return int.tryParse(payload.substring(_azkarPayloadPrefix.length));
}

/// One Azkar reminder ready to schedule: a single repeating notification.
@immutable
class AzkarReminderSlot {
  final AzkarReminderPreset preset;
  final int hour;
  final int minute;

  /// Whether the time was worked out from prayer times (false: a set time or
  /// the fallback).
  final bool followsPrayer;

  const AzkarReminderSlot({
    required this.preset,
    required this.hour,
    required this.minute,
    required this.followsPrayer,
  });

  int get id => azkarReminderId(preset);
  int? get weekday => preset.weekday;

  @override
  String toString() =>
      '${preset.name} ${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}'
      '${weekday == null ? '' : ' weekday $weekday'}${followsPrayer ? ' (after prayer)' : ''}';
}

/// Looks up a prayer time of the reminders' mosque on a day; null when none.
typedef PrayerTimeLookup = DateTime? Function(int prayerIndex, DateTime day);

/// Works out the reminders to schedule from [settings]. Pure: [prayerTimeOn]
/// is null when there is no mosque.
List<AzkarReminderSlot> resolveAzkarReminders(
  AzkarReminderSettings settings, {
  required DateTime now,
  PrayerTimeLookup? prayerTimeOn,
}) {
  final slots = <AzkarReminderSlot>[];
  for (final preset in settings.activePresets) {
    final setting = settings.presets[preset]!;
    int? minutes;
    var followsPrayer = false;
    if (setting.mode == AzkarReminderMode.afterPrayer &&
        preset.prayerIndex != null &&
        prayerTimeOn != null) {
      minutes = afterPrayerMinutes(preset.prayerIndex!, now, prayerTimeOn);
      followsPrayer = minutes != null;
    }
    minutes ??=
        parseHourMinute(setting.time) ?? parseHourMinute(preset.defaultTime)!;
    slots.add(AzkarReminderSlot(
      preset: preset,
      hour: minutes ~/ 60,
      minute: minutes % 60,
      followsPrayer: followsPrayer,
    ));
  }
  return slots;
}

/// The latest time of [prayerIndex] over the next
/// [kAzkarAfterPrayerWindowDays] days plus [kAzkarMinutesAfterPrayer], in
/// minutes since midnight, so one daily notification is after the prayer on
/// every one of those days. Days on another UTC offset (after a daylight
/// saving change) are left out so the clock jump doesn't push it an hour.
/// Null when there are no times, or the result would pass midnight.
@visibleForTesting
int? afterPrayerMinutes(
    int prayerIndex, DateTime now, PrayerTimeLookup prayerTimeOn) {
  final todayOffset = DateTime(now.year, now.month, now.day, 12).timeZoneOffset;
  int? latest;
  for (var d = 0; d < kAzkarAfterPrayerWindowDays; d++) {
    final day = DateTime(now.year, now.month, now.day + d, 12);
    if (day.timeZoneOffset != todayOffset) continue;
    final time = prayerTimeOn(prayerIndex, day);
    if (time == null) continue;
    final minutes = time.hour * 60 + time.minute;
    if (latest == null || minutes > latest) latest = minutes;
  }
  if (latest == null) return null;
  final result = latest + kAzkarMinutesAfterPrayer;
  return result < 24 * 60 ? result : null;
}

/// Reads the saved settings and works out the reminders to schedule now.
Future<List<AzkarReminderSlot>> loadAzkarReminderSlots() async {
  final settings = await AzkarReminderSettings.load();
  if (settings.activePresets.isEmpty) return const [];
  final service = PrayerService();
  final mosque = settings.mosqueUuid == null
      ? null
      : await service.storedMosque(settings.mosqueUuid!);
  return resolveAzkarReminders(
    settings,
    now: clock.now(),
    prayerTimeOn: mosque == null
        ? null
        : (index, day) => service.prayerTimeOn(mosque, index, day),
  );
}

/// When the iOS run-out warning rings: a day before the last prayer
/// notification, moved into 09:00–21:00. Null when that is already past.
DateTime? runOutWarningTime(DateTime lastPrayerNotification, DateTime now) {
  var at = lastPrayerNotification.subtract(const Duration(days: 1));
  final earliest = DateTime(at.year, at.month, at.day, 9);
  final latest = DateTime(at.year, at.month, at.day, 21);
  if (at.isBefore(earliest)) at = earliest;
  if (at.isAfter(latest)) at = latest;
  return at.isAfter(now) ? at : null;
}

/// The next time [slot] rings after [now], in [location].
@visibleForTesting
tz.TZDateTime firstOccurrence(
    AzkarReminderSlot slot, tz.Location location, DateTime now) {
  final nowTz = tz.TZDateTime.from(now, location);
  var at = tz.TZDateTime(
      location, nowTz.year, nowTz.month, nowTz.day, slot.hour, slot.minute);
  while (!at.isAfter(nowTz) ||
      (slot.weekday != null && at.weekday != slot.weekday)) {
    at = tz.TZDateTime(
        location, at.year, at.month, at.day + 1, slot.hour, slot.minute);
  }
  return at;
}

Future<tz.Location> _localLocation() async {
  tzl.initializeTimeZones();
  final location = tz.getLocation(await FlutterTimezone.getLocalTimezone());
  tz.setLocalLocation(location);
  return location;
}

/// Schedules [slots] as repeating notifications. Each one is on its own: an
/// error on one is logged and the others still go.
Future<void> scheduleAzkarReminderSlots(
  List<AzkarReminderSlot> slots, {
  AndroidScheduleMode androidScheduleMode =
      AndroidScheduleMode.inexactAllowWhileIdle,
}) async {
  if (slots.isEmpty) return;
  final strings = await AzkarReminderStrings.load();
  final location = await _localLocation();
  final details = NotificationDetails(
    iOS: const DarwinNotificationDetails(
      presentAlert: true,
      presentSound: true,
      presentBadge: false,
      interruptionLevel: InterruptionLevel.active,
    ),
    android: AndroidNotificationDetails(
      kAzkarAndroidChannelId,
      strings.channelName,
      channelDescription: strings.channelDescription,
      icon: 'notification_icon',
      category: AndroidNotificationCategory.reminder,
    ),
  );
  for (final slot in slots) {
    try {
      await flutterLocalNotificationsPlugin.zonedSchedule(
        slot.id,
        strings.title(slot.preset),
        strings.body(slot.preset),
        firstOccurrence(slot, location, clock.now()),
        details,
        androidScheduleMode: androidScheduleMode,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.wallClockTime,
        matchDateTimeComponents: slot.weekday == null
            ? DateTimeComponents.time
            : DateTimeComponents.dayOfWeekAndTime,
        payload: azkarPayload(slot.preset.azkarSetId),
      );
      Log.i('Azkar reminder scheduled: $slot');
    } catch (e, s) {
      Log.e('Could not schedule Azkar reminder $slot', error: e, stackTrace: s);
    }
  }
}

/// Schedules the iOS run-out warning, if [at] is set.
Future<void> scheduleRunOutWarning(DateTime at) async {
  try {
    final strings = await AzkarReminderStrings.load();
    final location = await _localLocation();
    await flutterLocalNotificationsPlugin.zonedSchedule(
      kRunOutWarningId,
      strings.runOutWarningTitle,
      strings.runOutWarningBody,
      tz.TZDateTime.from(at, location),
      const NotificationDetails(
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
          presentBadge: false,
          interruptionLevel: InterruptionLevel.active,
        ),
      ),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.wallClockTime,
      payload: kRunOutWarningPayload,
    );
    Log.i('Run-out warning scheduled at $at');
  } catch (e, s) {
    Log.e('Could not schedule the run-out warning', error: e, stackTrace: s);
  }
}

/// Android: replaces the Azkar reminders with the saved ones. Prayer alarms
/// (`scheduleAndroid`, `ringAlarm`) are separate and untouched.
Future<void> scheduleAzkarRemindersAndroid() async {
  var slots = const <AzkarReminderSlot>[];
  try {
    slots = await loadAzkarReminderSlots();
  } catch (e, s) {
    Log.e('Could not read Azkar reminders', error: e, stackTrace: s);
  }
  for (final preset in AzkarReminderPreset.values) {
    try {
      await flutterLocalNotificationsPlugin.cancel(azkarReminderId(preset));
    } catch (e, s) {
      Log.e('Could not cancel Azkar reminder ${preset.name}',
          error: e, stackTrace: s);
    }
  }
  if (slots.isEmpty) return;
  final exact = await canScheduleExactAzkarReminders();
  await scheduleAzkarReminderSlots(
    slots,
    // Never alarmClock: it would show an alarm icon and become the phone's
    // "next alarm" in place of the prayer.
    androidScheduleMode: exact
        ? AndroidScheduleMode.exactAllowWhileIdle
        : AndroidScheduleMode.inexactAllowWhileIdle,
  );
}

/// Android: whether reminders can ring on the minute. False when exact alarms
/// are not allowed; they then come a few minutes late.
Future<bool> canScheduleExactAzkarReminders() async {
  try {
    return await flutterLocalNotificationsPlugin
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>()
            ?.canScheduleExactNotifications() ??
        false;
  } catch (_) {
    return false;
  }
}

/// The times every preset of [settings] would ring at now, whether it is on
/// or not, for the settings page ("After Fajr · 6:36 AM").
Future<Map<AzkarReminderPreset, AzkarReminderSlot>> previewAzkarReminderSlots(
    AzkarReminderSettings settings) async {
  final allOn = AzkarReminderSettings(
    enabled: true,
    mosqueUuid: settings.mosqueUuid,
    presets: {
      for (final e in settings.presets.entries)
        e.key: AzkarReminderSetting(
            enabled: true, mode: e.value.mode, time: e.value.time),
    },
  );
  final service = PrayerService();
  final mosque = settings.mosqueUuid == null
      ? null
      : await service.storedMosque(settings.mosqueUuid!);
  final slots = resolveAzkarReminders(
    allOn,
    now: clock.now(),
    prayerTimeOn: mosque == null
        ? null
        : (index, day) => service.prayerTimeOn(mosque, index, day),
  );
  return {for (final slot in slots) slot.preset: slot};
}
