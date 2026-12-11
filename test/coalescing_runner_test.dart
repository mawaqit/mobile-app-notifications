import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app_notifications/src/coalescing_runner.dart';

void main() {
  test('a single call runs the task once', () async {
    final runner = CoalescingRunner();
    var runs = 0;
    await runner.run(() async => runs++);
    expect(runs, 1);
    expect(runner.isIdle, isTrue);
  });

  test('calls during a run merge into one more run that waits its turn',
      () async {
    final runner = CoalescingRunner();
    final gate = Completer<void>();
    var active = 0;
    var maxActive = 0;
    final starts = <int>[];

    Future<void> task() async {
      active++;
      maxActive = active > maxActive ? active : maxActive;
      starts.add(starts.length);
      if (starts.length == 1) await gate.future;
      await Future<void>.delayed(Duration.zero);
      active--;
    }

    final first = runner.run(task);
    final second = runner.run(task);
    final third = runner.run(task);
    expect(identical(second, third), isTrue,
        reason: 'callers that arrive during a run share the queued run');

    var secondDone = false;
    unawaited(second.then((_) => secondDone = true));
    await Future<void>.delayed(Duration.zero);
    expect(starts, [0], reason: 'the queued run waits for the first');

    gate.complete();
    await first;
    await second;

    expect(secondDone, isTrue);
    expect(starts, [0, 1], reason: 'three calls, two runs');
    expect(maxActive, 1, reason: 'runs never overlap');
    expect(runner.isIdle, isTrue);
  });

  test('a failed run does not block the queued run', () async {
    final runner = CoalescingRunner();
    final gate = Completer<void>();
    var runs = 0;

    final first = runner.run(() async {
      runs++;
      await gate.future;
      throw StateError('boom');
    });
    final second = runner.run(() async => runs++);

    gate.complete();
    await expectLater(first, throwsStateError);
    await second;
    expect(runs, 2);
    expect(runner.isIdle, isTrue);
  });

  test('a call after the queue drained starts a new run', () async {
    final runner = CoalescingRunner();
    var runs = 0;
    await runner.run(() async => runs++);
    await runner.run(() async => runs++);
    expect(runs, 2);
  });
}
