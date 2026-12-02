import 'package:perch_cli/perch_cli.dart';

import 'shell_rig.dart';

/// `run` with the cache-lock seams, kept out of `shell_rig.dart` so only the
/// lock tests depend on those parameters.
///
/// Pinned seams on `run()`: `DateTime Function()? clock` (used for the lock's
/// `startedAt`, for staleness, and for the wait deadline), `Duration?
/// lockPollInterval` and `Duration? lockTimeout`.
extension ShellRigLocking on ShellRig {
  Future<int> goLocked(
    List<String> args, {
    DateTime Function()? clock,
    Duration? lockPollInterval,
    Duration? lockTimeout,
    Map<String, String>? env,
    int hostPid = 777,
  }) {
    return run(
      args,
      runner: runnerFn,
      buildRunner: buildRunnerFn,
      out: out,
      err: err,
      operatingSystem: 'macos',
      environment: env ?? environment(),
      cacheRoot: cacheRoot,
      shellTemplate: shellTemplate,
      hostPid: hostPid,
      clock: clock,
      lockPollInterval: lockPollInterval,
      lockTimeout: lockTimeout,
    ).timeout(const Duration(seconds: 10));
  }
}
