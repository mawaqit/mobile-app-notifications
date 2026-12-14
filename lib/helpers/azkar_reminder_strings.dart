import 'package:mawaqit_mobile_i18n/gen_l10n/app_localizations.dart';

import '../models/azkar/azkar_reminder_settings.dart';
import 'localization_helper.dart';

/// Texts of Azkar reminder notifications, in the app's language.
class AzkarReminderStrings {
  const AzkarReminderStrings(this._l10n);

  final AppLocalizations _l10n;

  static Future<AzkarReminderStrings> load() async =>
      AzkarReminderStrings(await LocalizationHelper.getLocalization());

  String title(AzkarReminderPreset preset) => switch (preset) {
        AzkarReminderPreset.morning => _l10n.azkar_reminder_morning_title,
        AzkarReminderPreset.evening => _l10n.azkar_reminder_evening_title,
        AzkarReminderPreset.beforeSleep =>
          _l10n.azkar_reminder_before_sleep_title,
        AzkarReminderPreset.fridaySalawat => _l10n.azkar_reminder_salawat_title,
      };

  String body(AzkarReminderPreset preset) => switch (preset) {
        AzkarReminderPreset.morning => _l10n.azkar_reminder_morning_body,
        AzkarReminderPreset.evening => _l10n.azkar_reminder_evening_body,
        AzkarReminderPreset.beforeSleep =>
          _l10n.azkar_reminder_before_sleep_body,
        AzkarReminderPreset.fridaySalawat => _l10n.azkar_reminder_salawat_body,
      };

  /// Android notification channel name; same text as the app's main switch.
  String get channelName => _l10n.azkar_reminders;

  String get channelDescription => _l10n.azkar_reminders_channel_description;

  String get runOutWarningTitle => _l10n.prayer_notifications_run_out_title;

  String get runOutWarningBody => _l10n.prayer_notifications_run_out_body;
}
