import 'dart:io';

import 'package:perch_cli/perch_cli.dart';

import 'project_rig.dart';
import 'shell_rig.dart';

/// `run` with the host-facing seams (M7), kept out of the shared rigs so only
/// the tests that need them depend on them.
///
/// Pinned seams on `run()`:
/// - `List<String> Function(String directory)? listDir`: the names of the
///   entries of a directory (empty if there is none); default: the real file
///   system. Used to scan for JDKs.
/// - `bool Function(String path)? fileExists` and `FileReader? readFile`
///   (existing): also used by the JDK scan and the Android Studio JBR check.
/// - `void Function(String path, String target)? linkCreator`: creates a
///   symbolic link in the project copy; default `Link(path).createSync(...)`.
/// - `void Function(String path, String content)? lockWriter`: rewrites the
///   cache lock for a heartbeat; default `File(path).writeAsStringSync(
///   content, flush: true)`.
///
/// Every call is hermetic by default: no directories, no files, so nothing
/// of the machine the tests run on (its JDKs, its Android SDK) can show up.
List<String> noDirectories(String directory) => const <String>[];

/// A file system with no files, for the `fileExists` seam.
bool noFiles(String path) => false;

extension ShellRigHost on ShellRig {
  Future<int> goHost(
    List<String> args, {
    Map<String, String>? env,
    String operatingSystem = 'macos',
    List<String> Function(String directory)? listDir,
    bool Function(String path)? fileExists,
    FileReader? readFile,
    void Function(String path, String target)? linkCreator,
    void Function(String path, String content)? lockWriter,
    Duration? lockHeartbeatInterval,
    String? projectDir,
  }) {
    return run(
      args,
      runner: runnerFn,
      buildRunner: buildRunnerFn,
      out: out,
      err: err,
      operatingSystem: operatingSystem,
      environment: env ?? environment(),
      cacheRoot: cacheRoot,
      shellTemplate: shellTemplate,
      hostPid: 777,
      projectDir: projectDir,
      loaderTemplate: projectDir == null ? null : testLoader,
      listDir: listDir ?? noDirectories,
      fileExists: fileExists ?? noFiles,
      readFile: readFile,
      linkCreator: linkCreator,
      lockWriter: lockWriter,
      lockHeartbeatInterval: lockHeartbeatInterval,
      lockPollInterval: Duration.zero,
    ).timeout(const Duration(seconds: 20));
  }
}

/// A [FileSystemException] like the one a refused write or link raises.
FileSystemException refused(String path) =>
    FileSystemException('A required privilege is not held', path);
