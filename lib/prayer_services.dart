import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:mawaqit_core_logger/mawaqit_core_logger.dart';
import 'package:mawaqit_mobile_i18n/gen_l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/localization_helper.dart';
import 'models/mosque/detailed_mosque.dart';
import 'models/notification/notification_info_model.dart';
import 'models/prayers/prayer_notification.dart';

class PrayerService {
  final List<String> prayerKeys = [
    'FAJR_NOTIFICATION',
    'SHURUQ_NOTIFICATION',
    'DUHR_NOTIFICATION',
    'ASR_NOTIFICATION',
    'MAGRIB_NOTIFICATION',
    'ISHAA_NOTIFICATION',
    'IMSAK_NOTIFICATION',
  ];

  /// How many days ahead [getPrayers] looks for prayer times at most. Enough
  /// to fill iOS's 70 slots with a single prayer enabled, and a hard stop when
  /// the stored data has no usable times.
  static const _maxDaysAhead = 366;

  /// Lets tests run the iOS list rules on any host. Null in the app.
  @visibleForTesting
  static bool? debugIsIOSOverride;

  static bool get _isIOS => debugIsIOSOverride ?? Platform.isIOS;

  Future<List<NotificationInfoModel>> getPrayers() async {
    List<NotificationInfoModel> prayersList = [];
    var scheduledCount = 0;
    for (var key in prayerKeys) {
      var obj =
          await PrayerNotificationService().getPrayerNotificationFromDB(key);
      if (_check(obj) && await _hasStoredMosque(obj)) {
        scheduledCount++;
      }
    }

    if (scheduledCount == 0) {
      return prayersList;
    }

    int i = -1;
    while (prayersList.length < (_isIOS ? 70 : 10) &&
        i < _maxDaysAhead) {
      i++;
      for (var key in prayerKeys) {
        var obj =
            await PrayerNotificationService().getPrayerNotificationFromDB(key);
        var index = prayerKeys.indexOf(key);
        if (_check(obj)) {
          // The mosque can be gone while its notification settings stay
          // behind (mawaqit/mobile-app#3358); it has no times to schedule.
          if (!await _hasStoredMosque(obj)) {
            continue;
          }
          final mosque = await _getMosque(obj.mosqueUuid ?? '');

          var time = _getPrayerTime(mosque, key,
              time: clock.now().add(Duration(days: i)));
          var notificationData = await _getPrayerDataByIndex(mosque, index);
          var prayerName = await _getPrayerName(index);

          if (time == null) {
            continue;
          }

          int alarmId = (index * 1000000) + ((time.year % 100) * 10000) + (time.day * 100) + time.month;
          Log.i('Alarm ID: $alarmId');

          NotificationInfoModel prayer = NotificationInfoModel(
              mosqueName: mosque.name,
              sound: obj.notificationSound,
              prayerName: prayerName,
              time: time,
              notificationBeforeAthan: notificationData?.notificationBeforeAthan ?? 0,
              alarmId: alarmId,
              soundType: obj.soundType.name,
              playInSilent: obj.playInSilent,
              customVolumeEnabled: obj.customVolumeEnabled,
              adhanVolume: obj.adhanVolume,
              useFullAdhanIOS: obj.useFullAdhanIOS,
              muteWithVolumeKeys: obj.muteWithVolumeKeys,
              // The adhan pre-notification is a Fajr-only option; every other
              // prayer keeps the default beep whatever its record holds.
              preSound: index == 0 ? obj.preNotificationSound : 'DEFAULT',
              preSoundType:
                  index == 0 ? obj.preNotificationSoundType.name : 'none',
              preUseFullAdhanIOS: index == 0 && obj.preUseFullAdhanIOS,
              );

          prayersList.add(prayer);
        }
      }
    }
    prayersList.removeWhere((element) {
      return element.time!.isBefore(clock.now());
    });
    prayersList.sort(
      (a, b) => a.time!.millisecondsSinceEpoch
          .toString()
          .compareTo(b.time!.millisecondsSinceEpoch.toString()),
    );
    // The day limit above can leave fewer prayers than this.
    prayersList = prayersList.take(_isIOS ? 63 : 5).toList();
    return prayersList;
  }

  /// The stored data of the mosque [uuid], or null when the app has none.
  Future<DetailedMosque?> storedMosque(String uuid) async {
    final prefs = await SharedPreferences.getInstance();
    if (!prefs.containsKey(uuid)) return null;
    try {
      return await _getMosque(uuid);
    } catch (_) {
      return null;
    }
  }

  /// The time of prayer [prayerIndex] (0 = Fajr … 6 = Imsak) at [mosque] on
  /// the day of [day], or null when the mosque has none.
  DateTime? prayerTimeOn(DetailedMosque mosque, int prayerIndex, DateTime day) {
    if (prayerIndex < 0 || prayerIndex >= prayerKeys.length) return null;
    try {
      return _getPrayerTime(mosque, prayerKeys[prayerIndex], time: day);
    } catch (_) {
      return null;
    }
  }

  bool _check(PrayerNotification obj) {
    if (obj.notificationSound == 'SILENT' && obj.notificationBeforeAthan == 0) {
      return false;
    } else if (obj.notificationSound == null &&
        obj.notificationBeforeAthan == null) {
      return false;
    } else {
      return true;
    }
  }

  Future<PrayerNotification?> _getPrayerDataByIndex(
      DetailedMosque? mosque, int index) async {
    final nextPrayerKey = prayerKeys[index];
    final notificationData = await PrayerNotificationService()
        .getPrayerNotificationFromDB(nextPrayerKey);

    return notificationData;
  }

  Future<String> _getPrayerName(int index) async {
    AppLocalizations localizations = await LocalizationHelper.getLocalization();
    switch (index) {
      case 0:
        return localizations.fajr;
      case 1:
        return localizations.shuruq;
      case 2:
        return localizations.duhr;
      case 3:
        return localizations.asr;
      case 4:
        return localizations.maghrib;
      case 5:
        return localizations.isha;
      case 6:
        return localizations.imsak;
      default:
        return 'Unknown';
    }
  }

  DateTime? _getPrayerTime(DetailedMosque mosque, String key,
      {DateTime? time}) {
    var now = time ?? clock.now();

    var calendar = mosque.calendar;

    var index = prayerKeys.indexOf(key);

    if (index == 6) {
      if (mosque.imsakCalendar == null) return null;
      var imsakCalendar = mosque.imsakCalendar!;

      var monthCalendar =
          (imsakCalendar[now.month - 1] as Map<String, dynamic>).values.toList();
      if (monthCalendar.isEmpty || now.day - 1 >= monthCalendar.length) return null;
      var prayerTime = monthCalendar[now.day - 1];

      var todayTime = DateTime(
        now.year,
        now.month,
        now.day,
        int.parse(prayerTime.toString().split(':')[0]),
        int.parse(prayerTime.toString().split(':')[1]),
      );

      return todayTime;
    }
    if (calendar != null) {
      var monthCalendar =
          (calendar[now.month - 1] as Map<String, dynamic>).values.toList();
      if (monthCalendar.isEmpty || now.day - 1 >= monthCalendar.length) return null;
      var todayTimes = monthCalendar[now.day - 1];

      if (todayTimes == null || index >= todayTimes.length) return null;
      var prayerTime = todayTimes[index];

      var todayTime = DateTime(
        now.year,
        now.month,
        now.day,
        int.parse(prayerTime.toString().split(':')[0]),
        int.parse(prayerTime.toString().split(':')[1]),
      );

      return todayTime;
    }

    return null;
  }

  Future<DetailedMosque> _getMosque(String uuid) async {
    final db = await SharedPreferences.getInstance();
    final data = db.getString(uuid) ?? jsonEncode({});
    final Map<String, dynamic> mosqueJson = jsonDecode(data);
    final mosque = DetailedMosque.fromJson(mosqueJson);

    return mosque;
  }

  Future<bool> _hasStoredMosque(PrayerNotification obj) async =>
      (await SharedPreferences.getInstance()).containsKey(obj.mosqueUuid ?? '');

  Future<String?> getDeviceSound(String path) async {
    try {
      const savedAudio = 'SAVED_AUDIO';
      final prefs = await SharedPreferences.getInstance();
      final savedFilesJson = prefs.getString(savedAudio) ?? '';

      if (savedFilesJson.isNotEmpty) {
        final savedFiles = List<Map<String, String>>.from(
          jsonDecode(savedFilesJson).map((e) => Map<String, String>.from(e)),
        );

        for (var file in savedFiles) {
          if (file["path"] == path && await fileExists(file["path"]!)) {
            return file['name'];
          }
        }
      }
    } catch (e, stackTrace) {
      Log.e("Exception in getDeviceSound: $e", error: e, stackTrace: stackTrace);
    }
    return null;
  }

  Future<bool> fileExists(String path) async {
    try {
      File file = File(path);
      RandomAccessFile raf = file.openSync();
      raf.closeSync();
      return true;
    } catch (e) {
      return false;
    }
  }
}
