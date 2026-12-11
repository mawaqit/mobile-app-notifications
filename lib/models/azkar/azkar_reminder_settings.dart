import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The fixed Azkar reminders of v1 (design B · Presets).
///
/// [slot] is part of the notification id and must never change for a preset.
enum AzkarReminderPreset {
  /// After Fajr, or [defaultTime] when the mosque has no times.
  morning(slot: 1, azkarSetId: 27, prayerIndex: 0, defaultTime: '07:00'),

  /// After Asr, or [defaultTime] when the mosque has no times.
  evening(slot: 2, azkarSetId: 28, prayerIndex: 3, defaultTime: '17:00'),
  beforeSleep(slot: 3, azkarSetId: 29, defaultTime: '22:30'),
  fridaySalawat(
      slot: 4, azkarSetId: 108, defaultTime: '10:00', weekday: DateTime.friday);

  const AzkarReminderPreset({
    required this.slot,
    required this.azkarSetId,
    required this.defaultTime,
    this.prayerIndex,
    this.weekday,
  });

  final int slot;
  final int azkarSetId;

  /// `HH:mm`, local time.
  final String defaultTime;

  /// The prayer it follows (0 = Fajr … 5 = Isha), or null for a set time.
  final int? prayerIndex;

  /// [DateTime.monday] … [DateTime.sunday] for a weekly reminder, null for
  /// every day.
  final int? weekday;

  bool get canFollowPrayer => prayerIndex != null;

  static AzkarReminderPreset? byName(String? name) {
    for (final preset in values) {
      if (preset.name == name) return preset;
    }
    return null;
  }
}

/// When a preset rings.
enum AzkarReminderMode {
  /// A few minutes after its prayer (see [AzkarReminderPreset.prayerIndex]).
  afterPrayer,

  /// Every day (or every [AzkarReminderPreset.weekday]) at a set time.
  fixedTime;

  static AzkarReminderMode byName(String? name) =>
      name == fixedTime.name ? fixedTime : afterPrayer;
}

/// One preset's saved state.
@immutable
class AzkarReminderSetting {
  final bool enabled;
  final AzkarReminderMode mode;

  /// `HH:mm`. The time for [AzkarReminderMode.fixedTime], and the fallback
  /// when an after-prayer preset has no prayer times to follow.
  final String time;

  const AzkarReminderSetting({
    required this.enabled,
    required this.mode,
    required this.time,
  });

  factory AzkarReminderSetting.defaultFor(AzkarReminderPreset preset) =>
      AzkarReminderSetting(
        enabled: false,
        mode: preset.canFollowPrayer
            ? AzkarReminderMode.afterPrayer
            : AzkarReminderMode.fixedTime,
        time: preset.defaultTime,
      );

  factory AzkarReminderSetting.fromJson(
      AzkarReminderPreset preset, Object? json) {
    final fallback = AzkarReminderSetting.defaultFor(preset);
    if (json is! Map) return fallback;
    final time = json['time'];
    final mode = AzkarReminderMode.byName(json['mode'] as String?);
    return AzkarReminderSetting(
      enabled: json['enabled'] == true,
      mode: preset.canFollowPrayer ? mode : AzkarReminderMode.fixedTime,
      time: time is String && parseHourMinute(time) != null
          ? time
          : fallback.time,
    );
  }

  Map<String, Object> toJson() =>
      {'enabled': enabled, 'mode': mode.name, 'time': time};
}

/// Every Azkar reminder setting, stored as JSON under [prefsKey] by the app
/// and read by the scheduler.
@immutable
class AzkarReminderSettings {
  static const prefsKey = 'AZKAR_REMINDERS';
  static const version = 1;

  /// The master switch.
  final bool enabled;

  /// The mosque whose prayer times after-prayer presets follow.
  final String? mosqueUuid;
  final Map<AzkarReminderPreset, AzkarReminderSetting> presets;

  const AzkarReminderSettings({
    required this.enabled,
    required this.mosqueUuid,
    required this.presets,
  });

  static final off = AzkarReminderSettings(
    enabled: false,
    mosqueUuid: null,
    presets: {
      for (final p in AzkarReminderPreset.values)
        p: AzkarReminderSetting.defaultFor(p),
    },
  );

  /// Anything missing or broken reads as off, so prayer scheduling never
  /// depends on this data being valid.
  factory AzkarReminderSettings.fromJson(Object? json) {
    if (json is! Map) return off;
    final presets = json['presets'];
    return AzkarReminderSettings(
      enabled: json['enabled'] == true,
      mosqueUuid: json['mosqueUuid'] as String?,
      presets: {
        for (final p in AzkarReminderPreset.values)
          p: AzkarReminderSetting.fromJson(
              p, presets is Map ? presets[p.name] : null),
      },
    );
  }

  Map<String, Object?> toJson() => {
        'version': version,
        'enabled': enabled,
        'mosqueUuid': mosqueUuid,
        'presets': {
          for (final e in presets.entries) e.key.name: e.value.toJson(),
        },
      };

  /// The presets that should ring: the master switch and their own are on.
  List<AzkarReminderPreset> get activePresets => enabled
      ? [
          for (final p in AzkarReminderPreset.values)
            if (presets[p]?.enabled == true) p,
        ]
      : const [];

  static Future<AzkarReminderSettings> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefsKey);
      if (raw == null) return off;
      return AzkarReminderSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      return off;
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefsKey, jsonEncode(toJson()));
  }
}

/// `HH:mm` → minutes since midnight, or null when it isn't a valid time.
int? parseHourMinute(String value) {
  final parts = value.split(':');
  if (parts.length != 2) return null;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
    return null;
  }
  return h * 60 + m;
}
