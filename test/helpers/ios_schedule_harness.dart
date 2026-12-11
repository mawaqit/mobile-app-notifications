import 'dart:convert';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_local_notifications_platform_interface/flutter_local_notifications_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app_notifications/models/prayers/prayer_notification.dart';
import 'package:mobile_app_notifications/prayer_services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Runs the iOS scheduler on any host with fake platform channels and
/// records what it asks iOS to do, so its output can be compared with a
/// recorded golden file.
///
/// Times are written as local wall-clock strings, which keeps the files the
/// same on every machine whatever its time zone.
class IosScheduleHarness {
  static const _flnChannel =
      MethodChannel('dexterous.com/flutter/local_notifications');
  static const _fullAdhanChannel =
      MethodChannel('mobile_app_notifications/full_adhan_ios');
  static const _deviceInfoChannel =
      MethodChannel('dev.fluttercommunity.plus/device_info');
  static const _timezoneChannel = MethodChannel('flutter_timezone');

  /// Every call the scheduler made, in order.
  final List<Map<String, Object?>> events = [];

  /// Makes the fake iOS refuse to schedule these ids, to prove one failure
  /// can't take others down.
  bool Function(int id)? failZonedSchedule;

  String systemVersion = '18.0';
  String alarmAuthorization = 'unsupported';

  void setUp() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    FlutterLocalNotificationsPlatform.instance =
        IOSFlutterLocalNotificationsPlugin();
    PrayerService.debugIsIOSOverride = true;
    events.clear();
    failZonedSchedule = null;

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_flnChannel, (call) async {
      switch (call.method) {
        case 'cancelAll':
          events.add({'call': 'cancelAll'});
          return null;
        case 'zonedSchedule':
          final id = (call.arguments as Map)['id'] as int;
          if (failZonedSchedule?.call(id) ?? false) {
            throw PlatformException(code: 'test', message: 'refused $id');
          }
          events.add(_normaliseZonedSchedule(
              Map<String, Object?>.from(call.arguments as Map)));
          return null;
        case 'pendingNotificationRequests':
          return <Object>[];
      }
      events.add({'call': 'fln.${call.method}'});
      return null;
    });
    messenger.setMockMethodCallHandler(_fullAdhanChannel, (call) async {
      switch (call.method) {
        case 'cancelAllFullAdhan':
          events.add({'call': 'cancelAllFullAdhan'});
          return null;
        case 'scheduleFullAdhan':
          final prayers = (call.arguments as Map)['prayers'] as List;
          events.add({
            'call': 'scheduleFullAdhan',
            'prayers': [
              for (final p in prayers) _normaliseFullAdhan(Map.from(p as Map)),
            ],
          });
          return null;
        case 'getAlarmAuthorizationState':
        case 'requestAlarmAuthorization':
          return alarmAuthorization;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_deviceInfoChannel, (call) async {
      return <String, Object?>{
        'name': 'iPhone',
        'systemName': 'iOS',
        'systemVersion': systemVersion,
        'model': 'iPhone',
        'localizedModel': 'iPhone',
        'identifierForVendor': 'test',
        'isPhysicalDevice': 'true',
        'utsname': <String, Object?>{
          'sysname': 'Darwin',
          'nodename': 'iPhone',
          'release': '24',
          'version': '24',
          'machine': 'iPhone17,1',
        },
      };
    });
    messenger.setMockMethodCallHandler(_timezoneChannel, (call) async => 'UTC');
  }

  void tearDown() {
    debugDefaultTargetPlatformOverride = null;
    PrayerService.debugIsIOSOverride = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [
      _flnChannel,
      _fullAdhanChannel,
      _deviceInfoChannel,
      _timezoneChannel,
    ]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  }

  /// Runs [body] with the clock fixed at [now].
  Future<void> run(DateTime now, Future<void> Function() body) =>
      withClock(Clock.fixed(now), body);

  List<Map<String, Object?>> get scheduled => [
        for (final e in events)
          if (e['call'] == 'zonedSchedule') e
      ];

  String toJson() => const JsonEncoder.withIndent('  ').convert(events);

  static String _wall(DateTime local) =>
      local.toIso8601String().replaceFirst('.000', '');

  static final _payloadDate = RegExp(r'scheudle date: (\S+ \S+)');

  Map<String, Object?> _normaliseZonedSchedule(Map<String, Object?> args) {
    final iso = args.remove('scheduledDateTimeISO8601') as String;
    args.remove('scheduledDateTime');
    final zone = args.remove('timeZoneName');
    expect(zone, 'UTC', reason: 'harness pins the zone to UTC');
    final payload = args['payload'] as String?;
    return {
      'call': 'zonedSchedule',
      'at': _wall(DateTime.parse(iso).toLocal()),
      ...args,
      if (payload != null)
        'payload': payload.replaceFirstMapped(
          _payloadDate,
          (m) => 'scheudle date: ${_wall(DateTime.parse(m[1]!).toLocal())}',
        ),
    };
  }

  Map<String, Object?> _normaliseFullAdhan(Map<Object?, Object?> payload) {
    final millis = payload['fireDateMillis'] as int;
    return {
      'at': _wall(DateTime.fromMillisecondsSinceEpoch(millis)),
      for (final e in payload.entries)
        if (e.key != 'fireDateMillis') e.key as String: e.value,
    };
  }
}

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

const testMosqueUuid = 'golden-mosque';

String _hm(int minutes) {
  final m = minutes % (24 * 60);
  return '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
}

/// A full year of times that drift through the seasons like a real mosque,
/// so the scheduler's sorting and day rollover are exercised.
List<Map<String, Object>> _calendar() => [
      for (var month = 1; month <= 12; month++)
        {
          for (var day = 1; day <= 31; day++)
            day.toString().padLeft(2, '0'): () {
              final dayOfYear = (month - 1) * 30.5 + day;
              final s = math.sin((dayOfYear - 80) / 365 * 2 * math.pi);
              final fajr = 330 - (60 * s).round();
              final shuruq = fajr + 90 + (10 * s).round();
              const duhr = 13 * 60 + 5;
              final asr = 16 * 60 + (40 * s).round();
              final maghrib = 18 * 60 + 30 + (90 * s).round();
              final isha = maghrib + 80 + (20 * s).round();
              return [fajr, shuruq, duhr, asr, maghrib, isha].map(_hm).toList();
            }(),
        },
    ];

List<Map<String, Object>> _imsakCalendar() {
  final calendar = _calendar();
  return [
    for (final month in calendar)
      {
        for (final e in month.entries)
          e.key: () {
            final fajr = (e.value as List<String>).first.split(':');
            return _hm(int.parse(fajr[0]) * 60 + int.parse(fajr[1]) - 10);
          }(),
      },
  ];
}

const prayerKeys = {
  0: 'FAJR_NOTIFICATION',
  1: 'SHURUQ_NOTIFICATION',
  2: 'DUHR_NOTIFICATION',
  3: 'ASR_NOTIFICATION',
  4: 'MAGRIB_NOTIFICATION',
  5: 'ISHAA_NOTIFICATION',
  6: 'IMSAK_NOTIFICATION',
};

/// One scheduler scenario: the stored settings and the device state.
class IosScenario {
  final String name;
  final Map<int, PrayerNotification> records;
  final Map<String, Object> extraPrefs;
  final bool imsak;
  final String systemVersion;
  final String alarmAuthorization;
  final DateTime now;

  IosScenario(
    this.name,
    this.records, {
    this.extraPrefs = const {},
    this.imsak = false,
    this.systemVersion = '18.0',
    this.alarmAuthorization = 'unsupported',
    DateTime? now,
  }) : now = now ?? DateTime(2027, 2, 15, 10, 0);

  void applyTo(IosScheduleHarness harness) {
    harness.systemVersion = systemVersion;
    harness.alarmAuthorization = alarmAuthorization;
    SharedPreferences.setMockInitialValues({
      testMosqueUuid: jsonEncode({
        'uuid': testMosqueUuid,
        'name': 'Golden Mosque',
        'calendar': _calendar(),
        if (imsak) 'imsakCalendar': _imsakCalendar(),
      }),
      for (final e in records.entries)
        prayerKeys[e.key]!: jsonEncode(e.value.toJson()),
      ...extraPrefs,
    });
  }
}

PrayerNotification adhan(
  int prayer, {
  int before = 0,
  String sound = 'DEFAULT',
  SoundType soundType = SoundType.none,
  bool fullAdhan = false,
  String preSound = 'DEFAULT',
  SoundType preSoundType = SoundType.none,
  bool preFullAdhan = false,
}) =>
    PrayerNotification(
      prayer,
      testMosqueUuid,
      before,
      sound,
      soundType,
      useFullAdhanIOS: fullAdhan,
      preNotificationSound: preSound,
      preNotificationSoundType: preSoundType,
      preUseFullAdhanIOS: preFullAdhan,
    );

const _five = [0, 2, 3, 4, 5];

/// The settings combinations the iOS scheduler must keep producing
/// byte for byte.
final iosScenarios = <IosScenario>[
  IosScenario('nothing_enabled', {}),
  IosScenario('fajr_only', {0: adhan(0)}),
  IosScenario('five_adhan_only', {for (final p in _five) p: adhan(p)}),
  IosScenario('five_plus_shuruq', {
    for (final p in _five) p: adhan(p),
    1: adhan(1, before: 15),
  }),
  IosScenario('five_pre_adhan_plus_shuruq', {
    for (final p in _five) p: adhan(p, before: 10),
    1: adhan(1, before: 20),
  }),
  IosScenario(
      'ramadan_all_on_imsak_pre',
      {
        for (final p in _five) p: adhan(p, before: 10),
        1: adhan(1, before: 20),
        6: adhan(6, before: 5),
      },
      imsak: true),
  IosScenario('silent_adhan_pre_only', {
    for (final p in _five) p: adhan(p, before: 15, sound: 'SILENT'),
  }),
  IosScenario('custom_and_system_sounds', {
    0: adhan(0, sound: 'adhan_makkah.caf', soundType: SoundType.customSound),
    2: adhan(2,
        sound: '/var/sounds/missing.caf', soundType: SoundType.systemSound),
    3: adhan(3, sound: '', soundType: SoundType.systemSound),
  }),
  IosScenario('fajr_pre_adhan_ios18', {
    0: adhan(0,
        before: 15,
        preSound: 'adhan_fajr.caf',
        preSoundType: SoundType.customSound,
        preFullAdhan: true),
  }),
  IosScenario(
      'full_adhan_ios26_authorized',
      {
        for (final p in _five) p: adhan(p, fullAdhan: true, before: 10),
        0: adhan(0,
            fullAdhan: true,
            before: 15,
            preSound: 'adhan_fajr.caf',
            preSoundType: SoundType.customSound,
            preFullAdhan: true),
      },
      systemVersion: '26.1',
      alarmAuthorization: 'authorized'),
  IosScenario(
      'full_adhan_ios26_denied',
      {
        for (final p in _five) p: adhan(p, fullAdhan: true),
      },
      systemVersion: '26.1',
      alarmAuthorization: 'denied'),
  IosScenario('legacy_shuruq_key_12h_arabic', {
    1: adhan(1, before: 30),
    0: adhan(0, before: 15),
    4: adhan(4),
  }, extraPrefs: {
    'notificationBeforeShuruq': 25,
    '24_HOURS_FORMAT_SETTINGS': false,
    'MAWAQIT_LANGUAGE': 'ar',
  }),
  IosScenario(
      'late_evening_start',
      {
        for (final p in _five) p: adhan(p, before: 10),
      },
      now: DateTime(2027, 6, 30, 23, 50)),
];
