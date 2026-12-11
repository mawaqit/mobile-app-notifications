import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mawaqit_mobile_i18n/gen_l10n/app_localizations.dart';
import 'package:mobile_app_notifications/models/notification/notification_info_model.dart';
import 'package:mobile_app_notifications/src/ios_scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime(2027, 2, 15, 10, 0);
  late AppLocalizations en;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });

  /// [count] Duhr prayers on consecutive days, each with or without a
  /// pre-notification.
  List<NotificationInfoModel> duhrs(int count,
          {int before = 0, bool fullAdhan = false}) =>
      [
        for (var day = 1; day <= count; day++)
          NotificationInfoModel(
            mosqueName: 'Mosque',
            sound: 'DEFAULT',
            prayerName: en.duhr,
            time: DateTime(2027, 2, 15 + day, 13, 0),
            soundType: 'none',
            notificationBeforeAthan: before,
            alarmId: 2000000 + day,
            useFullAdhanIOS: fullAdhan,
          ),
      ];

  Future<IosSchedulePlan> plan(List<NotificationInfoModel> prayers,
          {bool fullAdhanSupported = false, int? cap}) =>
      withClock(
        Clock.fixed(now),
        () => cap == null
            ? planIosPrayerSchedule(prayers,
                fullAdhanSupported: fullAdhanSupported)
            : planIosPrayerSchedule(prayers,
                fullAdhanSupported: fullAdhanSupported, cap: cap),
      );

  test('no prayers, no notifications', () async {
    final result = await plan([]);
    expect(result.notifications, isEmpty);
    expect(result.fullAdhanPayloads, isEmpty);
  });

  test('the default cap is 63 adhan notifications', () async {
    final result = await plan(duhrs(80));
    expect(kIosPrayerNotificationCap, 63);
    expect(result.notifications, hasLength(63));
  });

  test('a pre-adhan + adhan pair can end one over the cap, as before',
      () async {
    final result = await plan(duhrs(40, before: 10), cap: 5);
    // 2 + 2 + 2: the third pair starts at 4 < 5 and adds two.
    expect(result.notifications, hasLength(6));
    expect(result.notifications.map((n) => n.id).take(2),
        [2000001 + 100000, 2000001]);
  });

  test('full adhan via AlarmKit does not use notification slots', () async {
    final result =
        await plan(duhrs(70, fullAdhan: true), fullAdhanSupported: true);
    expect(result.notifications, isEmpty);
    expect(result.fullAdhanPayloads, hasLength(70));
  });

  test('without AlarmKit, full adhan falls back to a normal notification',
      () async {
    final result = await plan(duhrs(3, fullAdhan: true));
    expect(result.notifications, hasLength(3));
    expect(result.fullAdhanPayloads, isEmpty);
  });

  test('an error keeps what was planned before it and is reported', () async {
    final prayers = duhrs(3)..[1].time = null;
    final result = await plan(prayers);
    expect(result.notifications.map((n) => n.id), [2000001]);
    expect(result.error, isNotNull);
  });
}
