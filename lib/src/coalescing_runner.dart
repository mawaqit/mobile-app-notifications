import 'package:flutter/foundation.dart';

/// Runs one async task at a time. A call that arrives while the task runs
/// queues exactly one more run, shared by every call that arrives meanwhile,
/// and its future completes once that run ends. So the newest state is always
/// applied last and runs never overlap.
class CoalescingRunner {
  Future<void>? _current;
  Future<void>? _queued;

  Future<void> run(Future<void> Function() task) {
    final queued = _queued;
    if (queued != null) return queued;
    final current = _current;
    if (current == null) return _current = _start(task);
    return _queued = current.then((_) {}, onError: (_) {}).then((_) {
      _queued = null;
      return _current = _start(task);
    });
  }

  Future<void> _start(Future<void> Function() task) {
    late final Future<void> run;
    run = Future<void>.sync(task).whenComplete(() {
      if (identical(_current, run)) _current = null;
    });
    return run;
  }

  @visibleForTesting
  bool get isIdle => _current == null && _queued == null;
}
