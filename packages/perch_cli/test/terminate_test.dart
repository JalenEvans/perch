import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:test/test.dart';

import 'cache_lock_test.dart' show lockJson;
import 'shell_build_plugins_test.dart' show rigFor;
import 'support/prepare_rig.dart';
import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// Termination (Ctrl-C) for the build commands.
///
/// - S1: `shell build` and `prepare` honor `terminate` while waiting on the
///   cache lock (exit 130, the foreign lock untouched, nothing built) and
///   between steps: after `flutter create`, after `pub get`, after the project
///   copy. Each exits 130, releases the lock, writes no stamp and runs
///   nothing further.
/// - S2: on terminate during the streamed build the child gets SIGINT first;
///   if it has not exited within `cancelGracePeriod` (`run()` param, default
///   10 s) it gets SIGKILL. Exit 130 either way.
final DateTime fixedNow = DateTime.utc(2026, 12, 2, 12);

/// A map that calls [onFirstRead] the first time it is read.
class TripMap extends MapBase<String, String> {
  TripMap(this._inner, this.onFirstRead);
  final Map<String, String> _inner;
  final void Function() onFirstRead;
  bool _tripped = false;

  void _trip() {
    if (_tripped) return;
    _tripped = true;
    onFirstRead();
  }

  @override
  String? operator [](Object? key) {
    _trip();
    return _inner[key];
  }

  @override
  void operator []=(String key, String value) => _inner[key] = value;

  @override
  void clear() => _inner.clear();

  @override
  Iterable<String> get keys {
    _trip();
    return _inner.keys;
  }

  @override
  String? remove(Object? key) => _inner.remove(key);

  @override
  Iterable<MapEntry<String, String>> get entries {
    _trip();
    return _inner.entries;
  }

  @override
  bool containsKey(Object? key) {
    _trip();
    return _inner.containsKey(key);
  }

  @override
  void forEach(void Function(String, String) action) {
    _trip();
    _inner.forEach(action);
  }

  @override
  Iterable<String> get values {
    _trip();
    return _inner.values;
  }

  @override
  int get length => _inner.length;
}

final Map<String, List<String>> commands = <String, List<String>>{
  'shell build': <String>['shell', 'build', '--shell', 'generic'],
  'prepare': <String>['prepare', '--shell', 'generic'],
};

void main() {
  group('while waiting on the cache lock', () {
    commands.forEach((name, args) {
      test('$name: 130, the foreign lock untouched, nothing built', () async {
        final rig = await ShellRig.create();
        final foreign = lockJson(pid: 4242, startedAt: fixedNow);
        File(rig.lockPath)
          ..createSync(recursive: true)
          ..writeAsStringSync(foreign);
        final build = StreamingBuild(rig, autoExit: 0);
        final stop = Completer<void>();
        unawaited(Future<void>.delayed(
          const Duration(milliseconds: 40),
          stop.complete,
        ));

        final code = await rig.goPrepare(
          args,
          projectDir: makeProject().path,
          build: build,
          terminate: stop.future,
          clock: () => fixedNow,
          lockTimeout: const Duration(hours: 1),
        );

        expect(code, 130);
        expect(File(rig.lockPath).readAsStringSync(), foreign);
        expect(rig.builds, isEmpty);
        expect(build.starts, isEmpty);
        expect(rig.stampExists, isFalse);
      });
    });
  });

  group('between steps (generic shell)', () {
    commands.forEach((name, args) {
      Future<void> check(
        String step,
        void Function(ShellRig, void Function()) arm,
        List<String> expectedBuilds, {
        bool plugins = false,
      }) async {
        // `pub get` only runs for a project with native plugins; their key
        // differs from the plain one, so the rig is built for the project.
        final project = makeProject(ProjectSpec(plugins: plugins));
        final rig = await rigFor(project);
        final build = StreamingBuild(rig, autoExit: 0);
        final stop = Completer<void>.sync();
        var callsAtStop = -1;
        var buildsAtStop = -1;
        arm(rig, () {
          callsAtStop = rig.calls.length;
          buildsAtStop = rig.builds.length;
          stop.complete();
        });

        final code = await rig.goPrepare(
          args,
          projectDir: project.path,
          build: build,
          terminate: stop.future,
        );

        expect(code, 130, reason: step);
        expect(
            rig.builds.map((c) => c.arguments.first).toList(), expectedBuilds);
        expect(rig.builds, hasLength(buildsAtStop));
        expect(rig.calls, hasLength(callsAtStop));
        expect(build.starts, isEmpty, reason: 'no build after $step');
        expect(File(rig.lockPath).existsSync(), isFalse);
        expect(rig.stampExists, isFalse);
      }

      test('$name: after flutter create', () async {
        await check(
          'create',
          (rig, trip) => rig.afterCreate = trip,
          <String>['create'],
        );
      });

      test('$name: after pub get (a project with native plugins)', () async {
        await check(
          'pub get',
          (rig, trip) => rig.afterPubGet = trip,
          <String>['create', 'pub'],
          plugins: true,
        );
      });
    });
  });

  group('between steps (project shell)', () {
    for (final entry in <String, List<String>>{
      'shell build': <String>['shell', 'build', '--shell', 'project'],
      'prepare': <String>['prepare', '--shell', 'project'],
    }.entries) {
      test('${entry.key}: after the project copy', () async {
        final rig = await ShellRig.create();
        final build = StreamingBuild(rig, autoExit: 0);
        final project = makeProject(const ProjectSpec(helper: true));
        final stop = Completer<void>.sync();

        final code = await rig.goPrepare(
          entry.value,
          projectDir: project.path,
          build: build,
          terminate: stop.future,
          // Read when the loader is injected, right after the copy.
          loaderTemplate: TripMap(testLoader, stop.complete),
        );

        expect(code, 130);
        expect(rig.builds, isEmpty, reason: 'no pub get, no build');
        expect(build.starts, isEmpty);
        expect(File(rig.lockPath).existsSync(), isFalse);
        expect(projectStampExists(rig, project), isFalse);
      });
    }
  });

  group('the streamed build gets SIGINT first, then SIGKILL', () {
    test('a child that exits on SIGINT only ever gets SIGINT', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig);
      final stop = Completer<void>();
      final done = rig.goPrepare(
        commands['prepare']!,
        projectDir: makeProject().path,
        build: build,
        terminate: stop.future,
        cancelGracePeriod: const Duration(milliseconds: 50),
      );
      await eventually(() => build.processes.isNotEmpty);
      stop.complete();

      expect(await done, 130);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(build.processes.single.signals, <ProcessSignal>[
        ProcessSignal.sigint,
      ]);
      expect(File(rig.lockPath).existsSync(), isFalse);
      expect(rig.stampExists, isFalse);
    });

    test('a child that ignores SIGINT is killed after the grace period',
        () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, ignoreSigint: true);
      final stop = Completer<void>();
      final done = rig.goPrepare(
        commands['prepare']!,
        projectDir: makeProject().path,
        build: build,
        terminate: stop.future,
        cancelGracePeriod: const Duration(milliseconds: 300),
      );
      await eventually(() => build.processes.isNotEmpty);
      final process = build.processes.single;
      stop.complete();

      await eventually(() => process.signals.isNotEmpty);
      expect(process.signals, <ProcessSignal>[ProcessSignal.sigint]);
      expect(process.finished, isFalse, reason: 'not killed before the grace');

      expect(await done, 130);
      expect(process.signals, <ProcessSignal>[
        ProcessSignal.sigint,
        ProcessSignal.sigkill,
      ]);
      expect(File(rig.lockPath).existsSync(), isFalse);
      expect(rig.stampExists, isFalse);
    });

    test('shell build cancels the same way', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, ignoreSigint: true);
      final stop = Completer<void>();
      final done = rig.goPrepare(
        commands['shell build']!,
        projectDir: makeProject().path,
        build: build,
        terminate: stop.future,
        cancelGracePeriod: const Duration(milliseconds: 50),
      );
      await eventually(() => build.processes.isNotEmpty);
      stop.complete();

      expect(await done, 130);
      expect(build.processes.single.signals, <ProcessSignal>[
        ProcessSignal.sigint,
        ProcessSignal.sigkill,
      ]);
    });

    test('a child that has already exited is not signalled', () async {
      final rig = await ShellRig.create();
      final build = StreamingBuild(rig, autoExit: 0);
      final stop = Completer<void>();
      final code = await rig.goPrepare(
        commands['prepare']!,
        projectDir: makeProject().path,
        build: build,
        terminate: stop.future,
        cancelGracePeriod: const Duration(milliseconds: 50),
      );
      stop.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(code, 0);
      expect(build.processes.single.signals, isEmpty);
    });
  });

  group('output that never closes after the kill', () {
    for (final entry in commands.entries) {
      test('${entry.key}: still exits 130 promptly, lock released', () async {
        final rig = await ShellRig.create();
        final build = StreamingBuild(
          rig,
          ignoreSigint: true,
          holdStreams: true,
        );
        final stop = Completer<void>();
        final watch = Stopwatch()..start();
        final done = rig.goPrepare(
          entry.value,
          projectDir: makeProject().path,
          build: build,
          terminate: stop.future,
          cancelGracePeriod: const Duration(milliseconds: 100),
          outputDrainTimeout: const Duration(milliseconds: 100),
        );
        await eventually(() => build.processes.isNotEmpty);
        stop.complete();

        expect(await done, 130);
        expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
        expect(build.processes.single.signals, <ProcessSignal>[
          ProcessSignal.sigint,
          ProcessSignal.sigkill,
        ]);
        expect(File(rig.lockPath).existsSync(), isFalse);
        expect(rig.stampExists, isFalse);
      });
    }
  });

  group('a Ctrl-C that also fails the captured step', () {
    for (final entry in commands.entries) {
      test('${entry.key}: flutter create fails + terminate: 130, cancelled',
          () async {
        final project = makeProject();
        final rig = await rigFor(project);
        final build = StreamingBuild(rig, autoExit: 0);
        final stop = Completer<void>.sync();
        rig.createExit = 130;
        rig.onCreateStart = stop.complete;

        final code = await rig.goPrepare(
          entry.value,
          projectDir: project.path,
          build: build,
          terminate: stop.future,
        );

        expect(code, 130);
        expect(rig.err.toString(), contains('Cancelled'));
        expect(rig.err.toString(), isNot(contains('failed with exit code')));
        expect(build.starts, isEmpty);
        expect(File(rig.lockPath).existsSync(), isFalse);
        expect(rig.stampExists, isFalse);
      });

      test('${entry.key}: pub get fails + terminate: 130, cancelled', () async {
        final project = makeProject(const ProjectSpec(plugins: true));
        final rig = await rigFor(project);
        final build = StreamingBuild(rig, autoExit: 0);
        final stop = Completer<void>.sync();
        rig.pubGetExit = 1;
        rig.onPubGetStart = stop.complete;

        final code = await rig.goPrepare(
          entry.value,
          projectDir: project.path,
          build: build,
          terminate: stop.future,
        );

        expect(code, 130);
        expect(rig.err.toString(), contains('Cancelled'));
        expect(rig.err.toString(), isNot(contains('failed with exit code')));
        expect(rig.builds.map((c) => c.arguments.first), <String>[
          'create',
          'pub',
        ]);
        expect(build.starts, isEmpty);
        expect(File(rig.lockPath).existsSync(), isFalse);
        expect(rig.stampExists, isFalse);
      });
    }

    test('without terminate a failing create is still exit 1 with the error',
        () async {
      final project = makeProject();
      final rig = await rigFor(project);
      final build = StreamingBuild(rig, autoExit: 0);
      rig.createExit = 1;

      final code = await rig.goPrepare(
        commands['prepare']!,
        projectDir: project.path,
        build: build,
      );

      expect(code, 1);
      expect(rig.err.toString(), contains('failed with exit code 1'));
      expect(rig.err.toString(), isNot(contains('Cancelled')));
    });

    test('without terminate a failing pub get is still exit 1', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      final build = StreamingBuild(rig, autoExit: 0);
      rig.pubGetExit = 1;

      final code = await rig.goPrepare(
        commands['prepare']!,
        projectDir: project.path,
        build: build,
      );

      expect(code, 1);
      expect(rig.err.toString(), contains('failed with exit code 1'));
    });
  });
}
