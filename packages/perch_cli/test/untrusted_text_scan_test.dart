import 'dart:io';

import 'package:test/test.dart';

/// A guard for the next one: text a phone controls (its `model`, and the
/// `message` of its status) must never be interpolated raw into output.
///
/// In every `lib/src/**/*.dart` file (not generated ones, not
/// `device_label.dart` which does the sanitizing), a string interpolation
/// (`${...}` or `$name`):
/// - that mentions `model` must wrap it in `sanitizeForTerminal(...)` or
///   `deviceLabel(...)`;
/// - that mentions `status.message` / `status!.message` must wrap it too;
/// - in the files that print device statuses (`wifi.dart`, `serve_command.dart`,
///   `serve/serve.dart`) a bare `message` is the status's: wrapped as well.
/// `toString()` lines (debug representations, never shown) and comments are
/// not looked at.
List<String> unsanitizedInterpolations(
  String source, {
  bool statusFile = false,
}) {
  final found = <String>[];
  final lines = source.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('//') || line.contains('toString()')) continue;
    for (final expression in _interpolations(line)) {
      final bare = _withoutWrappers(expression);
      final bad = RegExp(r'\bmodel\b').hasMatch(bare) ||
          RegExp(r'\bstatus!?\.message\b').hasMatch(bare) ||
          (statusFile &&
              RegExp(r'(^|[^.\w])message\b').hasMatch(_withoutChecks(bare)));
      if (bad) found.add('${i + 1}: ${line.trim()}');
    }
  }
  return found;
}

Iterable<String> _interpolations(String line) sync* {
  for (var i = 0; i < line.length; i++) {
    if (line[i] != r'$') continue;
    if (i + 1 < line.length && line[i + 1] == '{') {
      var depth = 0;
      for (var j = i + 1; j < line.length; j++) {
        if (line[j] == '{') depth++;
        if (line[j] == '}' && --depth == 0) {
          yield line.substring(i + 2, j);
          i = j;
          break;
        }
      }
    } else {
      final m = RegExp(r'^\w+').firstMatch(line.substring(i + 1));
      if (m != null) yield m[0]!;
    }
  }
}

/// [text] without tests of a `message` (`message == null`, `.isEmpty`, ...):
/// they do not print it.
String _withoutChecks(String text) => text.replaceAll(
    RegExp(r'\bmessage\s*(==|!=)\s*null|\bmessage\.(isEmpty|isNotEmpty)'), '');

/// [expression] without the calls that make text safe (nested parentheses
/// counted).
String _withoutWrappers(String expression) {
  var text = expression;
  for (final name in <String>['sanitizeForTerminal', 'deviceLabel']) {
    for (;;) {
      final at = text.indexOf('$name(');
      if (at < 0) break;
      var depth = 0;
      var end = text.length;
      for (var j = at + name.length; j < text.length; j++) {
        if (text[j] == '(') depth++;
        if (text[j] == ')' && --depth == 0) {
          end = j + 1;
          break;
        }
      }
      text = text.replaceRange(at, end, '');
    }
  }
  return text;
}

void main() {
  group('the scanner', () {
    test('flags a model that is not wrapped', () {
      expect(unsanitizedInterpolations(r"out.writeln('${d.model} is here');"),
          hasLength(1));
      expect(unsanitizedInterpolations(r"out.writeln('$model is here');"),
          hasLength(1));
      expect(
          unsanitizedInterpolations(
              r"'${devices.map((d) => d.model).join(', ')}'"),
          hasLength(1));
      expect(
          unsanitizedInterpolations(r"'${d.serial} ($model)'"), hasLength(1));
    });

    test('accepts the wrappers, nested or not', () {
      expect(
          unsanitizedInterpolations(
              r"'${sanitizeForTerminal(d.model)} and ${sanitizeForTerminal(x(y.model))}'"),
          isEmpty);
      expect(
          unsanitizedInterpolations(
              r"'${deviceLabel(model: d.model, appId: d.appId, now: n)}'"),
          isEmpty);
      expect(
          unsanitizedInterpolations(
              r"'${devices.map((d) => sanitizeForTerminal(d.model)).join(', ')}'"),
          isEmpty);
    });

    test('flags a status message, and a bare message in a status file', () {
      expect(unsanitizedInterpolations(r"'x ${status.message}'"), hasLength(1));
      expect(unsanitizedInterpolations(r"'x ${failed.status!.message}'"),
          hasLength(1));
      expect(unsanitizedInterpolations(r"'x $message'", statusFile: true),
          hasLength(1));
      expect(unsanitizedInterpolations(r"'x $message'"), isEmpty);
      expect(
          unsanitizedInterpolations(r"'${message == null ? '' : message}'",
              statusFile: true),
          hasLength(1));
      expect(
          unsanitizedInterpolations(
              r"'${message == null || message.isEmpty ? '' : sanitizeForTerminal(message)}'",
              statusFile: true),
          isEmpty);
      expect(
          unsanitizedInterpolations(r"'x ${sanitizeForTerminal(message)}'",
              statusFile: true),
          isEmpty);
    });

    test('exception messages and other text are not flagged', () {
      expect(
          unsanitizedInterpolations(r"'could not: ${e.message}'",
              statusFile: true),
          isEmpty);
      expect(unsanitizedInterpolations(r"'${d.serial} ${d.modelNumber}'"),
          isEmpty);
    });

    test('comments and toString lines are skipped', () {
      expect(unsanitizedInterpolations(r"// '${d.model}'"), isEmpty);
      expect(
          unsanitizedInterpolations(
              r"String toString() => 'PairedDevice(${info.model})';"),
          isEmpty);
    });
  });

  test('lib/src prints no phone text raw', () {
    const statusFiles = <String>{
      'wifi.dart',
      'serve_command.dart',
      'serve/serve.dart',
    };
    final root = Directory('lib/src');
    final problems = <String>[];
    for (final file in root.listSync(recursive: true).whereType<File>()) {
      final path = file.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart') ||
          path.endsWith('.g.dart') ||
          path.endsWith('/device_label.dart')) {
        continue;
      }
      final relative = path.substring('lib/src/'.length);
      for (final hit in unsanitizedInterpolations(
        file.readAsStringSync(),
        statusFile: statusFiles.contains(relative),
      )) {
        problems.add('$relative:$hit');
      }
    }
    expect(problems, isEmpty,
        reason: 'wrap phone text in sanitizeForTerminal(...) or '
            'deviceLabel(...):\n${problems.join('\n')}');
  });
}
