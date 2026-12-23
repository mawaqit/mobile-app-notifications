import 'package:clock/clock.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:intl/intl.dart';
import 'package:mawaqit_core_logger/mawaqit_core_logger.dart';
import 'package:mobile_app_notifications/models/alarm_authorization_state.dart';
import 'package:mobile_app_notifications/models/notification/notification_info_model.dart';
import 'package:mobile_app_notifications/models/prayers/prayer_name.dart';
import 'package:mobile_app_notifications/models/prayers/prayer_notification.dart';
import 'package:mobile_app_notifications/models/prayers/prayer_time_format.dart';
import 'package:mobile_app_notifications/prayer_services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzl;
import 'package:timezone/timezone.dart' as tz;

import 'azkar_reminders.dart';
import 'coalescing_runner.dart';
import 'full_adhan_ios_channel.dart';
import 'notification_plugin.dart';

Future<bool> checkIOSNotificationPermissions() async {
  final iosPlugin =
      flutterLocalNotificationsPlugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
  final permissionStatus = await iosPlugin?.checkPermissions();
  if (permissionStatus == null) {
    Log.i('Could not get permission status');
    return false;
  } else {
    Log.i('OverAll: ${permissionStatus.isEnabled}');
    Log.i('Alert: ${permissionStatus.isAlertEnabled}');
    Log.i('Badge: ${permissionStatus.isBadgeEnabled}');
    Log.i('Sound: ${permissionStatus.isSoundEnabled}');
    return permissionStatus.isEnabled &&
        permissionStatus.isAlertEnabled &&
        permissionStatus.isBadgeEnabled &&
        permissionStatus.isSoundEnabled;
  }
}

/// Whether this device can play the full adhan through AlarmKit (iOS 26+).
Future<bool> supportsFullAdhanIOS() async {
  try {
    final iosInfo = await DeviceInfoPlugin().iosInfo;
    return isFullAdhanSupportedVersion(iosInfo.systemVersion);
  } catch (e, s) {
    Log.e('Could not read iOS version; full adhan disabled',
        error: e, stackTrace: s);
    return false;
  }
}

/// The iOS Alarms permission that "Play full Adhan" needs. [unsupported] below
/// iOS 26, where AlarmKit doesn't exist.
Future<AlarmAuthorizationState> getAlarmAuthorizationState() async {
  if (!await supportsFullAdhanIOS()) return AlarmAuthorizationState.unsupported;
  return FullAdhanIOSChannel.getAuthorizationState();
}

/// Shows the iOS Alarms prompt if the user hasn't answered it yet, and returns
/// the resulting state. Once answered, iOS won't ask again; the user has to
/// change it in the iPhone Settings.
Future<AlarmAuthorizationState> requestAlarmAuthorization() async {
  if (!await supportsFullAdhanIOS()) return AlarmAuthorizationState.unsupported;
  return FullAdhanIOSChannel.requestAuthorization();
}

/// Whether a full-adhan prayer can go to AlarmKit. Otherwise it is scheduled
/// as a normal notification (the ~30 s clip) so it never goes silent.
@visibleForTesting
bool canScheduleFullAdhan(AlarmAuthorizationState state) => state.isAuthorized;

@visibleForTesting
bool isFullAdhanSupportedVersion(String systemVersion) {
  final major = int.tryParse(systemVersion.split('.').first.trim()) ?? 0;
  return major >= 26;
}

/// How many prayer notifications the iOS pass may queue. iOS keeps at most
/// 64 pending notifications per app; the last prayer can add a pre-adhan and
/// an adhan, so the pass can end at 64.
const int kIosPrayerNotificationCap = 63;

/// One notification the iOS pass hands to `UNUserNotificationCenter`.
@immutable
class IosPlannedNotification {
  final int id;
  final DateTime time;
  final String title;
  final String? body;
  final String? soundId;

  const IosPlannedNotification({
    required this.id,
    required this.time,
    required this.title,
    required this.body,
    required this.soundId,
  });
}

/// What one iOS pass schedules: normal notifications, in order, and the
/// full-adhan prayers for the native AlarmKit path.
@immutable
class IosSchedulePlan {
  final List<IosPlannedNotification> notifications;
  final List<Map<String, dynamic>> fullAdhanPayloads;

  /// Set when planning stopped on an error. [notifications] then holds what
  /// was planned before it, which is still scheduled (as the pass always
  /// did), and the full-adhan hand-off is skipped.
  final Object? error;
  final StackTrace? stackTrace;

  const IosSchedulePlan(this.notifications, this.fullAdhanPayloads,
      {this.error, this.stackTrace});

  static const empty = IosSchedulePlan([], []);

  /// The last prayer notification of the plan, AlarmKit included.
  DateTime? get lastPrayerTime {
    DateTime? last;
    for (final n in notifications) {
      if (last == null || n.time.isAfter(last)) last = n.time;
    }
    for (final p in fullAdhanPayloads) {
      final at =
          DateTime.fromMillisecondsSinceEpoch(p['fireDateMillis'] as int);
      if (last == null || at.isAfter(last)) last = at;
    }
    return last;
  }
}

final _iosPass = CoalescingRunner();

/// Clears and refills every iOS prayer notification. Calls that arrive while
/// a pass runs are merged into one more pass afterwards, so the newest
/// settings always win and two passes never interleave.
Future<void> scheduleIOS() => _iosPass.run(_scheduleIOSOnce);

Future<void> _scheduleIOSOnce() async {
  var plan = IosSchedulePlan.empty;
  var azkar = const <AzkarReminderSlot>[];
  try {
    // Clear all scheduled notifications (UN path + native AlarmKit path)
    await flutterLocalNotificationsPlugin.cancelAll();
    await FullAdhanIOSChannel.cancelAll();
    Log.i('Cleared previous Notifications');

    // Azkar reminders are read first only to size the prayer budget; they
    // are scheduled after prayer. With none on, prayer keeps today's cap.
    try {
      azkar = await loadAzkarReminderSlots();
    } catch (e, s) {
      Log.e('Could not read Azkar reminders; prayer only',
          error: e, stackTrace: s);
    }

    var prayersList = await PrayerService().getPrayers();

    // Below iOS 26, or without the Alarms permission, the native side rejects
    // AlarmKit alarms, so a full-adhan prayer would get no notification at
    // all; keep it on the UN path instead.
    final alarmAuthorization = await getAlarmAuthorizationState();
    final bool fullAdhanSupported = canScheduleFullAdhan(alarmAuthorization);
    Log.i('Full adhan alarm authorization: ${alarmAuthorization.name}');

    if (prayersList.isNotEmpty) {
      plan = await planIosPrayerSchedule(
        prayersList,
        fullAdhanSupported: fullAdhanSupported,
        cap: iosPrayerCapFor(azkar.length),
        strict: azkar.isNotEmpty,
      );

      for (final notification in plan.notifications) {
        await iosNotificationSchedular(
          notification.id,
          notification.time,
          notification.title,
          notification.body,
          notification.soundId,
        );
      }

      if (plan.error case final error?) {
        Log.e('Error in scheduleIOS: $error',
            error: error, stackTrace: plan.stackTrace);
      } else if (plan.fullAdhanPayloads.isNotEmpty) {
        // Hand off full-adhan prayers to the native AlarmKit-based scheduler.
        // Done after the UN notifications so a single channel call carries
        // all prayers.
        await FullAdhanIOSChannel.schedule(plan.fullAdhanPayloads);
        Log.i('Full adhan handoff: ${plan.fullAdhanPayloads.length} prayer(s)');
      }
    }
  } catch (e, s) {
    Log.e('Error in scheduleIOS: $e', error: e, stackTrace: s);
  }

  // Azkar after prayer, each step on its own, so nothing here can stop or
  // undo a prayer notification.
  if (azkar.isNotEmpty) {
    await scheduleAzkarReminderSlots(azkar);
    final last = plan.lastPrayerTime;
    final warningAt =
        last == null ? null : runOutWarningTime(last, clock.now());
    if (warningAt != null) await scheduleRunOutWarning(warningAt);
  }

  try {
    final pending =
        await flutterLocalNotificationsPlugin.pendingNotificationRequests();
    Log.i('iOS pending notifications count: ${pending.length} '
        '(prayer ${plan.notifications.length}, azkar ${azkar.length})');
  } catch (e, s) {
    Log.e('Could not read pending notifications', error: e, stackTrace: s);
  }
}

/// The prayer budget for a pass with [azkarSlots] Azkar reminders: today's
/// cap when there are none, otherwise what is left of the cap after the
/// reminders and the run-out warning (1 slot always stays free for CarPlay).
int iosPrayerCapFor(int azkarSlots) => azkarSlots == 0
    ? kIosPrayerNotificationCap
    : kIosPrayerNotificationCap - azkarSlots - 1;

/// Works out the iOS prayer notifications for [prayersList] without touching
/// iOS: titles, sounds, ids and times, at most [cap] normal notifications
/// (one more when the last prayer adds a pre-adhan and an adhan, unless
/// [strict], which never goes past [cap]). Full-adhan
/// prayers go to [IosSchedulePlan.fullAdhanPayloads] and don't count.
Future<IosSchedulePlan> planIosPrayerSchedule(
  List<NotificationInfoModel> prayersList, {
  required bool fullAdhanSupported,
  int cap = kIosPrayerNotificationCap,
  bool strict = false,
}) async {
  if (prayersList.isEmpty) return IosSchedulePlan.empty;

  SharedPreferences prefs = await SharedPreferences.getInstance();
  final List<IosPlannedNotification> notifications = [];
  // Payloads for prayers that should be played by the native AlarmKit-based
  // implementation instead of the UN notification path (full adhan).
  final List<Map<String, dynamic>> fullAdhanPayloads = [];
  int i = 0, j = 0;

  try {
    while (i < prayersList.length && j < cap) {
      final notificationsBefore = notifications.length;
      final payloadsBefore = fullAdhanPayloads.length;
      final jBefore = j;

      var prayer = prayersList[i];
      int index = await PrayersName().getPrayerIndex(prayer.prayerName ?? '');

      // Fetch prayer translations and preset strings
      String translatedPrayerName = prayer.prayerName ?? 'Unknown';
      String minutesToAthan =
          await PrayersName().getStringText(prayer.notificationBeforeAthan);
      String inText = await PrayersName().getInText();

      // Pre-notification logic
      var preNotificationTime = prayer.time!
          .subtract(Duration(minutes: prayer.notificationBeforeAthan));

      /// PRE NOTIFICATION
      if (index != 1 &&
          prayer.notificationBeforeAthan != 0 &&
          preNotificationTime.isAfter(clock.now()) &&
          prayer.hasPreAdhan) {
        // Fajr adhan reminder: titled and played like the Shuruq one.
        String minutes =
            await PrayersName().getMinutesText(prayer.notificationBeforeAthan);
        String title =
            '$translatedPrayerName $inText ${prayer.notificationBeforeAthan} $minutes';
        if (prayer.preUseFullAdhanIOS && fullAdhanSupported) {
          fullAdhanPayloads.add({
            'alarmId': prayer.alarmId + 100000,
            'fireDateMillis': preNotificationTime.millisecondsSinceEpoch,
            'prayerIndex': index,
            'title': title,
            'body': prayer.mosqueName,
            'soundAssetId': prayer.preSound,
            'soundType': prayer.preSoundType,
          });
          Log.i(
              'Full adhan pre notification queued for native for ${prayer.prayerName} at: $preNotificationTime Id: ${prayer.alarmId + 100000}');
        } else {
          String? soundFile;
          if (prayer.preSoundType == SoundType.systemSound.name) {
            soundFile = await PrayerService().getDeviceSound(prayer.preSound);
          }
          notifications.add(IosPlannedNotification(
            id: prayer.alarmId + 100000,
            time: preNotificationTime,
            title: title,
            body: prayer.mosqueName,
            soundId: soundFile ?? prayer.preSound,
          ));
          Log.i(
              'Adhan pre notification planned for ${prayer.prayerName} at: $preNotificationTime Id: ${prayer.alarmId + 100000}');
          j++;
        }
      } else if (index != 1 &&
          prayer.notificationBeforeAthan != 0 &&
          preNotificationTime.isAfter(clock.now())) {
        String title =
            '${prayer.notificationBeforeAthan} $minutesToAthan $translatedPrayerName';
        notifications.add(IosPlannedNotification(
          id: prayer.alarmId + 100000,
          time: preNotificationTime,
          title: title,
          body: prayer.mosqueName,
          soundId: null,
        ));
        Log.i(
            'Pre Notification planned for ${prayer.prayerName} at: $preNotificationTime Id: ${prayer.alarmId + 100000}');
        j++;
      }

      // Main Athan notification logic
      String prayerTime = DateFormat('HH:mm').format(prayer.time!);
      DateTime notificationTime = prayer.time!;
      //Fetch App Language
      String languageCode = await PrayersName().getLanguage();
      //Fetch App time format
      bool is24HourFormat = await PrayerTimeFormat().get24HoursFormatSetting();
      // Make notification time on the base of TIME FORMAT and SELECTED LANGUAGE from APP
      String formatedPrayerTime = PrayerTimeFormat().getFormattedPrayerTime(
          prayerTime: prayerTime,
          timeFormat: is24HourFormat,
          selectedLanguage: languageCode);
      String notificationTitle = '$translatedPrayerName $formatedPrayerTime';
      int notificationBeforeShuruq;

      // Handle Shuruq timing if the prayer is Fajr (index == 1)
      if (index == 1) {
        // The lead time lives on the Shuruq record; the legacy prefs key wins
        // while it exists (app builds that predate the move, or before the app
        // has started once to migrate it).
        notificationBeforeShuruq = prefs.getInt('notificationBeforeShuruq') ??
            prayer.notificationBeforeAthan;
        notificationTime =
            prayer.time!.subtract(Duration(minutes: notificationBeforeShuruq));
        String minutes =
            await PrayersName().getMinutesText(notificationBeforeShuruq);
        notificationTitle =
            '$translatedPrayerName $inText $notificationBeforeShuruq $minutes';
      }

      if (prayer.sound != 'SILENT' && notificationTime.isAfter(clock.now())) {
        // Hand off to native AlarmKit path when enabled — the UN sound is
        // capped at ~30s, so the full adhan can't play through it.
        if (prayer.useFullAdhanIOS && fullAdhanSupported) {
          fullAdhanPayloads.add({
            'alarmId': prayer.alarmId,
            'fireDateMillis': notificationTime.millisecondsSinceEpoch,
            'prayerIndex': index,
            'title': notificationTitle,
            'body': prayer.mosqueName,
            'soundAssetId': prayer.sound,
            'soundType': prayer.soundType,
          });
          Log.i(
              'Full adhan queued for native for ${prayer.prayerName} at: $notificationTime with Id: ${prayer.alarmId}');
        } else {
          String? soundFile;
          if (prayer.soundType == SoundType.systemSound.name &&
              prayer.sound?.isNotEmpty == true) {
            soundFile =
                await PrayerService().getDeviceSound(prayer.sound ?? "");
          }
          notifications.add(IosPlannedNotification(
            id: prayer.alarmId,
            time: notificationTime,
            title: notificationTitle,
            body: prayer.mosqueName,
            soundId: soundFile ?? prayer.sound,
          ));
          Log.i(
              'Notification planned for ${prayer.prayerName} at: $notificationTime with Id: ${prayer.alarmId}');
          j++;
        }
      }

      // In strict mode a prayer whose pre-adhan and adhan don't both fit is
      // left out, so the total never passes the cap.
      if (strict && j > cap) {
        notifications.removeRange(notificationsBefore, notifications.length);
        fullAdhanPayloads.removeRange(payloadsBefore, fullAdhanPayloads.length);
        j = jBefore;
        break;
      }

      // Move to the next prayer
      i++;
    }
  } catch (e, s) {
    return IosSchedulePlan(notifications, fullAdhanPayloads,
        error: e, stackTrace: s);
  }
  return IosSchedulePlan(notifications, fullAdhanPayloads);
}

Future<void> iosNotificationSchedular(int? id, DateTime date, String? title,
    String? body, String? soundId) async {
  try {
    final iOSPlatformChannelSpecifics = DarwinNotificationDetails(
        sound: soundId == 'DEFAULT' ? null : soundId,
        presentSound: true,
        presentAlert: true,
        presentBadge: true,
        interruptionLevel: InterruptionLevel.critical);

    final platformChannelSpecifics = NotificationDetails(
      iOS: iOSPlatformChannelSpecifics,
    );

    tzl.initializeTimeZones();
    final timeZoneName = await FlutterTimezone.getLocalTimezone();
    final location = tz.getLocation(timeZoneName);
    tz.setLocalLocation(tz.getLocation(timeZoneName));
    final scheduledDate = tz.TZDateTime.from(date, location);

    tz.TZDateTime now = tz.TZDateTime.from(clock.now(), location);
    if (now.isAfter(scheduledDate)) return;

    await flutterLocalNotificationsPlugin.zonedSchedule(
      id!,
      title,
      body,
      scheduledDate,
      platformChannelSpecifics,
      androidScheduleMode: AndroidScheduleMode.alarmClock,
      payload: 'scheudle date: $scheduledDate , sound id: $soundId',
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.wallClockTime,
    );
  } catch (e, s) {
    Log.e("Exception iosNotificationSchedular", error: e, stackTrace: s);
  }
}
