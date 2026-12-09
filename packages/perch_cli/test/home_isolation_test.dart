import 'dart:io';

import 'package:test/test.dart';

/// No test may read or write the user's real `~/.perch` (`serve-devices.json`,
/// `serve.json`, `projects.json`). A test that pairs a phone into the real
/// devices file leaves fake phones in the user's `perch serve` for ever.
///
/// What leads there, and what this scans the test sources for (a source scan,
/// so it never touches a real home):
/// - a `PerchServeConfig(...)` without `devicesFile:` (its default is
///   `~/.perch/serve-devices.json`); the rigs pass a temp file, and
///   `devicesFile: null` keeps none. A construction that does no I/O says so
///   with `// home-ok` on the line;
/// - a call of the CLI's `run(...)` without `environment:` (it then reads the
///   process environment, so the real HOME);
/// - the rigs themselves must not build a config without the devices file
///   (`ServeRig` asserts the file is under its temp directory).
const String marker = 'home-ok';

/// The text of the argument list of the call that opens at [open] (the index
/// of its `(`), strings and comments left out.
String? argumentsAt(String source, int open) {
  var depth = 0;
  for (var i = open; i < source.length; i++) {
    final c = source[i];
    if (c == "'" || c == '"') {
      final quote = c;
      i++;
      while (i < source.length && source[i] != quote) {
        if (source[i] == r'\') i++;
        i++;
      }
      continue;
    }
    if (c == '(') depth++;
    if (c == ')' && --depth == 0) return source.substring(open + 1, i);
  }
  return null;
}

/// [source] with its `//` comments blanked (same length, so offsets hold).
String withoutComments(String source) => source.replaceAllMapped(
      RegExp(r'(?<!:)//[^\n]*'),
      (m) => ' ' * m[0]!.length,
    );

/// `file:line` of every call of [name] (not a method, not a longer name)
/// whose arguments lack [required], unless the line says [marker].
List<String> callsWithout(
  String path,
  String source,
  String name,
  String required,
) {
  final found = <String>[];
  final lines = source.split('\n');
  final code = withoutComments(source);
  for (final m in RegExp('(?<![\\w.])$name\\(').allMatches(code)) {
    final line = code.substring(0, m.start).split('\n').length;
    if (lines[line - 1].contains(marker)) continue;
    final args = argumentsAt(code, m.end - 1);
    if (args == null) continue;
    // A declaration or a function type, not a call.
    final before = code.substring(0, m.start).trimRight();
    if (RegExp(r'(Future<int>|int|void|Function|class|new|const)$')
        .hasMatch(before)) {
      continue;
    }
    if (!args.contains(required)) found.add('$path:$line');
  }
  return found;
}

void main() {
  group('the scanner', () {
    test('finds a config without a devices file', () {
      expect(
        callsWithout('x', "final c = PerchServeConfig(host: '1');",
            'PerchServeConfig', 'devicesFile:'),
        <String>['x:1'],
      );
      expect(
        callsWithout(
            'x',
            "final c = PerchServeConfig(host: '1', devicesFile: null);",
            'PerchServeConfig',
            'devicesFile:'),
        isEmpty,
      );
      expect(
        callsWithout('x', "final c = PerchServeConfig(host: '1'); // home-ok",
            'PerchServeConfig', 'devicesFile:'),
        isEmpty,
      );
    });

    test('finds a run() without an environment, and skips look-alikes', () {
      expect(
        callsWithout(
            'x', 'await run(<String>[], out: o);', 'run', 'environment:'),
        <String>['x:1'],
      );
      expect(
        callsWithout('x', "await run(a, environment: {'HOME': h});", 'run',
            'environment:'),
        isEmpty,
      );
      expect(callsWithout('x', 'rig.run(a); prerun(b);', 'run', 'environment:'),
          isEmpty);
      expect(callsWithout('x', "run(a, b: ')'); ", 'run', 'environment:'),
          <String>['x:1']);
    });
  });

  test('every test builds its serve config with a devices file', () {
    final problems = <String>[];
    for (final file in Directory('test').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      if (file.path.endsWith('home_isolation_test.dart')) continue;
      problems.addAll(callsWithout(file.path, file.readAsStringSync(),
          'PerchServeConfig', 'devicesFile:'));
    }
    expect(problems, isEmpty,
        reason: 'would use ~/.perch/serve-devices.json; pass a temp '
            '`devicesFile:` (or null), or mark a construction that does no '
            'I/O with `// home-ok`');
  });

  test('every CLI run in a test names its environment', () {
    final problems = <String>[];
    for (final file in Directory('test').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      if (file.path.endsWith('home_isolation_test.dart')) continue;
      final source = file.readAsStringSync();
      final code = withoutComments(source);
      // Only the CLI's run(): the calls that pass a runner.
      for (final m in RegExp(r'(?<![\w.])run\(').allMatches(code)) {
        final args = argumentsAt(code, m.end - 1);
        if (args == null || !args.contains('runner:')) continue;
        if (args.contains('environment:')) continue;
        final line = code.substring(0, m.start).split('\n').length;
        problems.add('${file.path}:$line');
      }
    }
    expect(problems, isEmpty,
        reason: 'run() without `environment:` reads the real HOME');
  });

  test('no test reads the process environment outside test/support', () {
    final problems = <String>[];
    for (final file in Directory('test').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final path = file.path.replaceAll(r'\\', '/');
      if (path.contains('test/support/') ||
          path.endsWith('home_isolation_test.dart')) {
        continue;
      }
      final lines = file.readAsStringSync().split('\n');
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains('Platform.environment') &&
            !lines[i].contains(marker)) {
          problems.add('$path:${i + 1}');
        }
      }
    }
    expect(problems, isEmpty,
        reason: 'pass an explicit environment; or mark with `// home-ok`');
  });

  test('lib reads the process environment nowhere (only bin/perch.dart)', () {
    final problems = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final lines = withoutComments(file.readAsStringSync()).split('\n');
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains('Platform.environment')) {
          problems.add('${file.path}:${i + 1}');
        }
      }
    }
    expect(problems, isEmpty,
        reason: 'inject the environment from bin/perch.dart');
  });

  test('the serve rig keeps its devices file under its temp directory', () {
    final source = File('test/support/serve_rig.dart').readAsStringSync();
    expect(source, contains('StateError('),
        reason: 'ServeRig must refuse a config whose devices file is not the '
            "rig's own");
    expect(source, isNot(contains('build(named)')),
        reason:
            'a fallback that builds without #devicesFile uses the real home');
  });
}
