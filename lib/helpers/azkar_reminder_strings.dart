import '../models/azkar/azkar_reminder_settings.dart';

/// Texts of Azkar reminder notifications.
///
/// TEMPORARY: these texts are English only. Every one of them must move to a
/// Crowdin key (mawaqit-mobile-i18n) before the app ships the feature; once
/// the keys exist, [load] reads them through `LocalizationHelper` again.
class AzkarReminderStrings {
  const AzkarReminderStrings();

  static Future<AzkarReminderStrings> load() async =>
      const AzkarReminderStrings();

  // Crowdin keys: azkar_reminder_<preset>_title.
  String title(AzkarReminderPreset preset) => switch (preset) {
        AzkarReminderPreset.morning => 'Morning azkar',
        AzkarReminderPreset.evening => 'Evening azkar',
        AzkarReminderPreset.beforeSleep => 'Azkar before sleep',
        AzkarReminderPreset.fridaySalawat => 'Salawat on the Prophet ﷺ',
      };

  // Crowdin keys: azkar_reminder_<preset>_body.
  String body(AzkarReminderPreset preset) => switch (preset) {
        AzkarReminderPreset.morning =>
          'Start your day with the remembrance of Allah.',
        AzkarReminderPreset.evening =>
          'End your day with the remembrance of Allah.',
        AzkarReminderPreset.beforeSleep =>
          'Take a few minutes of remembrance before you rest.',
        AzkarReminderPreset.fridaySalawat =>
          "It's Friday. Send blessings upon the Prophet ﷺ.",
      };

  // Crowdin key: azkar_reminders_channel_name.
  String get channelName => 'Azkar reminders';

  // Crowdin key: azkar_reminders_channel_description.
  String get channelDescription =>
      'Daily and Friday reminders to read your azkar';

  // Crowdin key: prayer_notifications_run_out_title.
  String get runOutWarningTitle => 'Prayer notifications end tomorrow';

  // Crowdin key: prayer_notifications_run_out_body.
  String get runOutWarningBody => 'Open MAWAQIT to schedule your next prayers.';
}
