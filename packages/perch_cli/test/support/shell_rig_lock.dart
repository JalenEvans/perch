import 'package:perch_cli/perch_cli.dart';

import 'shell_rig.dart';

/// `run` with the cache-lock seams, kept out of `shell_rig.dart` so only the
/// lock tests depend on those parameters.
///
/// Pinned seams on `run()`:
/// - `DateTime Function()? clock`: the lock's `startedAt`/`heartbeatAt`, the
///   staleness check, and the wait deadline.
/// - `Duration? lockPollInterval` (default 1s) and `Duration? lockTimeout`
///   (default 15 min).
/// - `Duration? lockHeartbeatInterval` (default 30s): how often the holder
///   rewrites `heartbeatAt`.
/// - `Duration? lockStaleAfter` (default 2 min): a lock is stale when
///   `clock() - heartbeatAt` exceeds this, and an unparseable lock is stale
///   when its file's mtime is older than this.
extension ShellRigLocking on ShellRig {
  Future<int> goLocked(
    List<String> args, {
    DateTime Function()? clock,
    Duration? lockPollInterval,
    Duration? lockTimeout,
    Duration? lockHeartbeatInterval,
    Duration? lockStaleAfter,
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
      lockHeartbeatInterval: lockHeartbeatInterval,
      lockStaleAfter: lockStaleAfter,
      listDir: noDirectories,
      fileExists: noFiles,
    ).timeout(const Duration(seconds: 10));
  }
}
