import 'dart:io';

import 'package:perch_cli/src/project_build.dart' show relativeInsideResolved;
import 'package:test/test.dart';

import 'support/platform.dart';

/// The project copy leaves out the shell cache when it lives inside the
/// project (T-708). That check compares two paths after resolving symbolic
/// links, and must follow the same rules as `samePath` and
/// `relativePathInside`: `\` and `/` alike, the case of a drive letter ignored.
///
/// `String? relativeInsideResolved(String path, String root, {String
/// Function(String path)? resolve})` (`lib/src/project_build.dart`; the
/// project copy uses it): [path] relative to [root] (`/`-separated) when it
/// is strictly inside it, after both went through [resolve]; null when it is
/// not inside, or when [resolve] throws a [FileSystemException] for either.
/// [resolve] defaults to `Directory(p).resolveSymbolicLinksSync()`.
String same(String path) => path;

void main() {
  String? inside(String path, String root) =>
      relativeInsideResolved(path, root, resolve: same);

  group('Windows-style paths', () {
    test(r'a \ cache inside a \ project', () {
      expect(
        inside(r'C:\work\app\.perch\shells', r'C:\work\app'),
        '.perch/shells',
      );
    });

    test('a drive letter in another case', () {
      expect(inside(r'c:\work\app\cache', r'C:\work\app'), 'cache');
      expect(inside(r'C:\work\app\cache', r'c:\work\app'), 'cache');
    });

    test('mixed separators', () {
      expect(inside('C:/work/app/cache', r'C:\work\app'), 'cache');
      expect(inside(r'C:\work\app/cache\deep', 'C:/work/app'), 'cache/deep');
    });

    test('trailing separators', () {
      expect(inside(r'C:\work\app\cache\', r'C:\work\app\'), 'cache');
    });

    test('the project itself, a sibling, another drive, the parent', () {
      expect(inside(r'C:\work\app', r'C:\work\app'), isNull);
      expect(inside(r'C:\work\app2\cache', r'C:\work\app'), isNull);
      expect(inside(r'D:\work\app\cache', r'C:\work\app'), isNull);
      expect(inside(r'C:\work', r'C:\work\app'), isNull);
    });

    test('a project at the drive root', () {
      expect(inside(r'C:\cache', r'C:\'), 'cache');
    });
  });

  group('POSIX paths', () {
    test('inside', () {
      expect(inside('/work/app/.perch/shells', '/work/app'), '.perch/shells');
      expect(inside('/work/app/cache/', '/work/app/'), 'cache');
    });

    test('not inside', () {
      expect(inside('/work/app', '/work/app'), isNull);
      expect(inside('/work/app2/cache', '/work/app'), isNull);
      expect(inside('/work', '/work/app'), isNull);
      expect(inside('/Work/app/cache', '/work/app'), isNull,
          reason: 'case-sensitive');
    });

    test('a project at the root', () {
      expect(inside('/cache', '/'), 'cache');
    });
  });

  group('Windows short (8.3) names, as on a CI runner', () {
    // `resolveSymbolicLinksSync` expands C:\Users\RUNNER~1 to the long name.
    String expand(String p) => p
        .replaceAll('RUNNER~1', 'runneradmin')
        .replaceAll('PROJEC~1', 'project');

    test('the same short prefix on both sides', () {
      expect(
        relativeInsideResolved(
          r'C:\Users\RUNNER~1\AppData\Local\Temp\project\.perch_cache',
          r'C:\Users\RUNNER~1\AppData\Local\Temp\project',
          resolve: expand,
        ),
        '.perch_cache',
      );
    });

    test('a short name on one side only: both are expanded, so still inside',
        () {
      expect(
        relativeInsideResolved(
          r'C:\Users\RUNNER~1\Temp\project\cache',
          r'C:\Users\runneradmin\Temp\project',
          resolve: expand,
        ),
        'cache',
      );
      expect(
        relativeInsideResolved(
          r'C:\Users\runneradmin\Temp\project\cache',
          r'C:\Users\RUNNER~1\Temp\project',
          resolve: expand,
        ),
        'cache',
      );
    });

    test('a short name on a path that is NOT inside stays outside', () {
      expect(
        relativeInsideResolved(
          r'C:\Users\RUNNER~1\Temp\other\cache',
          r'C:\Users\runneradmin\Temp\project',
          resolve: expand,
        ),
        isNull,
      );
    });
  });

  group('resolving', () {
    test('both paths go through the resolver, which may differ', () {
      final real = <String, String>{
        '/link/cache': '/real/app/cache',
        '/app-link': '/real/app',
      };
      expect(
        relativeInsideResolved(
          '/link/cache',
          '/app-link',
          resolve: (p) => real[p]!,
        ),
        'cache',
      );
    });

    test('a cache that resolves outside the project is not inside', () {
      expect(
        relativeInsideResolved(
          '/app/cache',
          '/app',
          resolve: (p) => p == '/app/cache' ? '/elsewhere/cache' : p,
        ),
        isNull,
      );
    });

    test('a resolver that throws for the path: null', () {
      expect(
        relativeInsideResolved(
          '/app/cache',
          '/app',
          resolve: (p) => throw FileSystemException('gone', p),
        ),
        isNull,
      );
    });

    test('a resolver that throws for the root: null', () {
      expect(
        relativeInsideResolved(
          '/app/cache',
          '/app',
          resolve: (p) =>
              p == '/app' ? throw FileSystemException('gone', p) : p,
        ),
        isNull,
      );
    });

    test('the resolver may give Windows paths in another case', () {
      expect(
        relativeInsideResolved(
          'cache',
          'app',
          resolve: (p) => p == 'cache' ? r'c:\work\app\cache' : r'C:\work\app',
        ),
        'cache',
      );
    });
  });

  group('the real file system', () {
    late Directory project;
    setUp(() => project = Directory.systemTemp.createTempSync('perch_inside_'));
    tearDown(() => project.deleteSync(recursive: true));

    test('a cache directory inside the project', () {
      Directory('${project.path}/.perch/shells').createSync(recursive: true);
      expect(
        relativeInsideResolved('${project.path}/.perch/shells', project.path),
        '.perch/shells',
      );
    });

    test('a cache outside the project', () {
      final other = Directory.systemTemp.createTempSync('perch_other_');
      addTearDown(() => other.deleteSync(recursive: true));
      expect(relativeInsideResolved(other.path, project.path), isNull);
    });

    test('a cache that does not exist cannot be resolved: null', () {
      expect(
        relativeInsideResolved('${project.path}/missing', project.path),
        isNull,
      );
    });

    test('a cache reached through a symlink', () {
      Directory('${project.path}/cache').createSync();
      final other = Directory.systemTemp.createTempSync('perch_via_link_');
      addTearDown(() => other.deleteSync(recursive: true));
      Link('${other.path}/alias').createSync('${project.path}/cache');
      expect(
        relativeInsideResolved('${other.path}/alias', project.path),
        'cache',
      );
    }, skip: symlinkSkip);
  });
}
