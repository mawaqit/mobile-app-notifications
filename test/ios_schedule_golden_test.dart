import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app_notifications/src/ios_scheduler.dart';

import 'helpers/ios_schedule_harness.dart';

/// Prayer notifications on iOS must not change while the scheduler is
/// reworked (Azkar reminders, mawaqit/mobile-app#3276). The golden files were
/// recorded from the scheduler as it was at e08d365, before any change; every
/// scenario must still produce exactly the same calls.
///
/// Re-record only on purpose: `flutter test --update-goldens test/ios_schedule_golden_test.dart`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final harness = IosScheduleHarness();
  setUp(harness.setUp);
  tearDown(harness.tearDown);

  for (final scenario in iosScenarios) {
    test('iOS schedule is unchanged: ${scenario.name}', () async {
      scenario.applyTo(harness);
      await harness.run(scenario.now, scheduleIOS);

      final file = File('test/goldens/ios_schedule/${scenario.name}.json');
      final actual = '${harness.toJson()}\n';
      if (autoUpdateGoldenFiles) {
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(actual);
        return;
      }
      expect(file.existsSync(), isTrue,
          reason:
              'missing golden ${file.path}; record it with --update-goldens');
      expect(actual, file.readAsStringSync());
    });
  }
}
