import 'package:mawaqit_mobile_i18n/gen_l10n/app_localizations.dart';

import '../models/azkar/azkar_reminder_settings.dart';
import 'localization_helper.dart';

/// Texts of Azkar reminder notifications.
///
/// TEMPORARY: the texts below that have no key yet are English only. Every
/// one of them must move to a Crowdin key (mawaqit-mobile-i18n) before the
/// app ships the feature; the preset names already come from Crowdin.
class AzkarReminderStrings {
  final AppLocalizations _l10n;

  AzkarReminderStrings(this._l10n);

  static Future<AzkarReminderStrings> load() async =>
      AzkarReminderStrings(await LocalizationHelper.getLocalization());

  String title(AzkarReminderPreset preset) => switch (preset) {
        AzkarReminderPreset.morning => _l10n.azkar_short_morning,
        AzkarReminderPreset.evening => _l10n.azkar_short_evening,
        AzkarReminderPreset.beforeSleep => _l10n.azkar_short_before_sleep,
        AzkarReminderPreset.fridaySalawat => _l10n.azkar_short_salawat,
      };

  // TODO(#3276): Crowdin key.
  String get body => 'Tap to start reading';

  // TODO(#3276): Crowdin key.
  String get channelName => 'Azkar reminders';

  // TODO(#3276): Crowdin key.
  String get channelDescription => 'Reminders to read your azkar';

  // TODO(#3276): Crowdin key.
  String get runOutWarningTitle => 'Prayer notifications stop soon';

  // TODO(#3276): Crowdin key.
  String get runOutWarningBody => 'Open MAWAQIT to keep them coming.';
}
