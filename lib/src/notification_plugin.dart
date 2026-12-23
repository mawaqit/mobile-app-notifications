import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Shared `flutter_local_notifications` instance used by every code path that
/// posts, schedules, cancels, or queries notifications in this package.
final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
    FlutterLocalNotificationsPlugin();

/// Called with the payload of a tapped notification while the app runs.
typedef NotificationTapCallback = void Function(String? payload);

NotificationTapCallback? _onNotificationTap;

void _handleResponse(NotificationResponse response) =>
    _onNotificationTap?.call(response.payload);

Future<void> init() async {
  const initializationSettingsIOS = DarwinInitializationSettings(
    requestSoundPermission: true,
    requestBadgePermission: true,
    requestAlertPermission: true,
  );
  const initializationSettings = InitializationSettings(
    iOS: initializationSettingsIOS,
    android: AndroidInitializationSettings('@mipmap/ic_launcher'),
  );
  await flutterLocalNotificationsPlugin.initialize(
    initializationSettings,
    onDidReceiveNotificationResponse:
        _onNotificationTap == null ? null : _handleResponse,
  );
}

/// Listens for notification taps without asking for any permission (the
/// prompt stays where [init] is called). Later [init] calls keep the handler.
Future<void> setNotificationTapHandler(NotificationTapCallback onTap) async {
  _onNotificationTap = onTap;
  const initializationSettings = InitializationSettings(
    iOS: DarwinInitializationSettings(
      requestSoundPermission: false,
      requestBadgePermission: false,
      requestAlertPermission: false,
    ),
    android: AndroidInitializationSettings('@mipmap/ic_launcher'),
  );
  await flutterLocalNotificationsPlugin.initialize(
    initializationSettings,
    onDidReceiveNotificationResponse: _handleResponse,
  );
}

/// The payload of the notification that launched the app, if a tap did.
Future<String?> launchNotificationPayload() async {
  final details =
      await flutterLocalNotificationsPlugin.getNotificationAppLaunchDetails();
  if (details?.didNotificationLaunchApp != true) return null;
  return details!.notificationResponse?.payload;
}
