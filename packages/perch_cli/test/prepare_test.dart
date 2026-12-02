import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import 'support/project_rig.dart';
import 'support/prepare_rig.dart';
import 'support/shell_rig.dart';

/// `perch prepare [--project D] [--shell S] [--flavor F]`: `perch shell build`
/// with live build output.
///
/// - Same flags, shell choice, cache, lock, pruning and last-line apk path as
///   `shell build`; bad flags exit 64 before anything runs.
/// - Only `flutter build apk` goes through the `BuildStarter` (`run(
///   buildStarter:)`): its stdout goes to `out` and its stderr to `err` while
///   it runs. `create` and `pub get` stay on the captured `BuildRunner`.
/// - A build failure (non-zero exit or the process cannot start) exits 1, no
///   stamp, lock released. A termination signal kills the build, releases the
///   lock and exits 130.
void main() {
  group('flags', () {
    for (final bad in <List<String>>[
      <String>['prepare', '--shell', 'nonsense'],
      <String>['prepare', '--bogus'],
      <String>['prepare', 'extra'],
      <String>['prepare', '--project'],
    ]) {
      test('${bad.join(' ')} exits 64 and runs nothing', () async {
        final rig = await ShellRig.create();
        final build = StreamingBuild(rig, autoExit: 0);
        final code = await rig.goPrepare(
          bad,
          projectDir: makeProject().path,
          build: build,
        );
        expect(code, 64);
        expect(build.starts, isEmpty);
        expect(rig.builds, isEmpty);
        expect(rig.calls, isEmpty);
      });
    }

    test('--project D overrides the working project', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, autoExit: 0);
      final project = makeProject(const ProjectSpec(helper: true));
      final code = await rig.goPrepare(
        <String>['prepare', '--project', project.path, '--shell', 'project'],
        projectDir: '/does/not/exist',
        build: build,
      );
      expect(code, 0);
      expect(build.starts, hasLength(1));
    });
  });

  group('the generic shell', () {
    test('creates captured, builds streamed, prints the apk last', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, autoExit: 0, script: <String>['hi']);
      final code = await rig.goPrepare(
        <String>['prepare', '--shell', 'generic'],
        projectDir: makeProject().path,
        build: build,
      );
      expect(code, 0);
      expect(rig.builds.any((c) => c.arguments.first == 'create'), isTrue);
      expect(rig.builds.any((c) => c.arguments.contains('apk')), isFalse,
          reason: 'the build itself is streamed, not captured');
      expect(build.starts, hasLength(1));
      // The same absolute SDK binary as the captured `flutter create`: a bare
      // `flutter` would depend on PATH order (wrong SDK, Windows).
      expect(build.starts.single.executable, '${rig.sdkRoot}/bin/flutter');
      expect(
        build.starts.single.executable,
        rig.builds.first.executable,
      );
      expect(build.starts.single.arguments.take(2), <String>['build', 'apk']);
      expect(rig.outLines.last, rig.apkPath);
      expect(rig.out.toString(), contains('hi'));
      expect(rig.stampExists, isTrue);
    });

    test('a cache hit starts nothing and prints the path', () async {
      final rig = await ShellRig.create();
      rig.putApk();
      final build = StreamingBuild(rig, autoExit: 0);
      expect(
        await rig.goPrepare(
          <String>['prepare', '--shell', 'generic'],
          projectDir: makeProject().path,
          build: build,
        ),
        0,
      );
      expect(build.starts, isEmpty);
      expect(rig.builds, isEmpty);
      expect(rig.outLines.last, rig.apkPath);
    });

    test('the build runs under the lock, which is gone afterwards', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, autoExit: 0);
      await rig.goPrepare(
        <String>['prepare', '--shell', 'generic'],
        projectDir: makeProject().path,
        build: build,
      );
      expect(build.lockAtStart, isNotNull);
      expect(File(rig.lockPath).existsSync(), isFalse);
      expect(build.stampAtStart, isFalse);
    });
  });

  group('the project shell', () {
    test('builds the project copy; --flavor reaches flutter build', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, autoExit: 0);
      final project = makeProject(const ProjectSpec(helper: true));
      final code = await rig.goPrepare(
        <String>['prepare', '--shell', 'project', '--flavor', 'dev'],
        projectDir: project.path,
        build: build,
      );
      expect(code, 0);
      final args = build.starts.single.arguments;
      expect(build.starts.single.executable, '${rig.sdkRoot}/bin/flutter');
      expect(args.take(2), <String>['build', 'apk']);
      expect(args, containsAllInOrder(<String>['--flavor', 'dev']));
      expect(rig.builds.any((c) => c.arguments.contains('apk')), isFalse);
      expect(projectStampExists(rig, project, flavor: 'dev'), isTrue);
      expect(rig.outLines.last, endsWith('app-dev-debug.apk'));
    });

    test('auto picks the project shell for native code', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, autoExit: 0);
      final project = makeProject(const ProjectSpec(helper: true));
      expect(
        await rig.goPrepare(
          <String>['prepare'],
          projectDir: project.path,
          build: build,
        ),
        0,
      );
      expect(rig.builds.any((c) => c.arguments.first == 'create'), isFalse);
      expect(build.starts, hasLength(1));
    });
  });

  group('live output', () {
    test('lines reach out and err while the build is still running', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig);
      final done = rig.goPrepare(
        <String>['prepare', '--shell', 'generic'],
        projectDir: makeProject().path,
        build: build,
      );
      await eventually(() => build.processes.isNotEmpty);
      final process = build.processes.single;

      process.stdoutText('Running Gradle task assembleDebug...\n');
      await eventually(
        () => rig.out.toString().contains('Running Gradle task'),
      );
      process.stderrText('warning: something\n');
      await eventually(() => rig.err.toString().contains('warning: something'));

      expect(process.finished, isFalse,
          reason: 'output was forwarded before the process exited');
      expect(rig.out.toString(), isNot(contains('warning: something')));
      expect(rig.err.toString(), isNot(contains('Running Gradle task')));

      await process.finish(0);
      expect(await done, 0);
      expect(rig.outLines.last, rig.apkPath);
    });

    test('output split mid-line arrives complete', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig);
      final done = rig.goPrepare(
        <String>['prepare', '--shell', 'generic'],
        projectDir: makeProject().path,
        build: build,
      );
      await eventually(() => build.processes.isNotEmpty);
      build.processes.single
        ..stdoutText('Built ')
        ..stdoutText('the thing\n');
      await build.processes.single.finish(0);
      await done;
      expect(rig.out.toString(), contains('Built the thing'));
    });
  });

  group('failures', () {
    test('a non-zero build exits 1: no stamp, lock released', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, autoExit: 1, script: <String>['boom']);
      expect(
        await rig.goPrepare(
          <String>['prepare', '--shell', 'generic'],
          projectDir: makeProject().path,
          build: build,
        ),
        1,
      );
      expect(rig.stampExists, isFalse);
      expect(File(rig.lockPath).existsSync(), isFalse);
      expect(rig.out.toString(), contains('boom'));
    });

    test('a build that cannot start exits 1 with a message', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig)..throwOnStart = true;
      expect(
        await rig.goPrepare(
          <String>['prepare', '--shell', 'generic'],
          projectDir: makeProject().path,
          build: build,
        ),
        1,
      );
      expect(rig.err.toString(), isNotEmpty);
      expect(rig.stampExists, isFalse);
      expect(File(rig.lockPath).existsSync(), isFalse);
    });

    test('exit 0 without an apk is a failure', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, autoExit: 0)..writeApk = false;
      expect(
        await rig.goPrepare(
          <String>['prepare', '--shell', 'generic'],
          projectDir: makeProject().path,
          build: build,
        ),
        1,
      );
      expect(rig.stampExists, isFalse);
    });
  });

  group('cancel', () {
    test('a termination signal kills the build and exits 130', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig);
      final stop = Completer<void>();
      final done = rig.goPrepare(
        <String>['prepare', '--shell', 'generic'],
        projectDir: makeProject().path,
        build: build,
        terminate: stop.future,
      );
      await eventually(() => build.processes.isNotEmpty);
      stop.complete();

      expect(await done, 130);
      expect(build.processes.single.killed, isTrue);
      expect(File(rig.lockPath).existsSync(), isFalse);
      expect(rig.stampExists, isFalse);
    });

    test('a signal after the build finished changes nothing', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, autoExit: 0);
      final stop = Completer<void>();
      final code = await rig.goPrepare(
        <String>['prepare', '--shell', 'generic'],
        projectDir: makeProject().path,
        build: build,
        terminate: stop.future,
      );
      stop.complete();
      expect(code, 0);
      expect(build.processes.single.killed, isFalse);
    });
  });
}
