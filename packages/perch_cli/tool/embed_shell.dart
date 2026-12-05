// Regenerates lib/src/shell_template.g.dart from apps/perch_shell.
//
// Usage (from packages/perch_cli):
//   dart run tool/embed_shell.dart           # write the file
//   dart run tool/embed_shell.dart --check   # exit 1 if the file is stale
import 'dart:io';

import 'package:perch_cli/perch_cli.dart' show generateShellTemplateSource;

const _output = 'packages/perch_cli/lib/src/shell_template.g.dart';
const _shellDir = 'apps/perch_shell';

Future<void> main(List<String> args) async {
  final check = args.contains('--check');
  final unknown = args.where((a) => a != '--check').toList();
  if (unknown.isNotEmpty) {
    stderr.writeln('usage: dart run tool/embed_shell.dart [--check]');
    exit(64);
  }

  final root = _repoRoot();
  final shell = Directory('${root.path}/$_shellDir');

  final files = <String, String>{};
  void add(File file) {
    final rel =
        file.path.substring(shell.path.length + 1).replaceAll(r'\', '/');
    // Normalize line endings so a Windows autocrlf checkout embeds the same
    // bytes as a Unix one.
    files[rel] = file.readAsStringSync().replaceAll('\r\n', '\n');
  }

  for (final name in ['pubspec.yaml', 'analysis_options.yaml']) {
    final f = File('${shell.path}/$name');
    if (!f.existsSync()) {
      stderr.writeln('error: missing ${f.path}');
      exit(1);
    }
    add(f);
  }
  final lib = Directory('${shell.path}/lib');
  if (lib.existsSync()) {
    for (final e in lib.listSync(recursive: true, followLinks: false)) {
      if (e is File && e.path.endsWith('.dart')) add(e);
    }
  }
  final kotlin =
      Directory('${shell.path}/android/app/src/main/kotlin/dev/perch/shell');
  if (kotlin.existsSync()) {
    // Recursive, so the Kotlin can be organized in subfolders. Only src/main
    // is read: src/test (JVM unit tests) is never embedded.
    for (final e in kotlin.listSync(recursive: true, followLinks: false)) {
      if (e is File && e.path.endsWith('.kt')) add(e);
    }
  }

  // Android resources: only the XML files (the launcher PNGs are skipped).
  final res = Directory('${shell.path}/android/app/src/main/res');
  if (res.existsSync()) {
    for (final e in res.listSync(recursive: true, followLinks: false)) {
      if (e is File && e.path.endsWith('.xml')) add(e);
    }
  }

  // `dart format` moves an over-long literal onto its own line after the `=`.
  // Emit that shape so the generated file is already format-stable.
  final source = generateShellTemplateSource(files)
      .replaceFirst('kShellTemplate = ', 'kShellTemplate =\n    ');
  final out = File('${root.path}/$_output');

  if (check) {
    // The generated file itself may also have been checked out with CRLF.
    if (!out.existsSync() ||
        out.readAsStringSync().replaceAll('\r\n', '\n') != source) {
      stderr.writeln(
        'error: $_output is out of date with $_shellDir. '
        'Run: cd packages/perch_cli && dart run tool/embed_shell.dart',
      );
      exit(1);
    }
    stdout.writeln('$_output is up to date (${files.length} files).');
    return;
  }

  out.writeAsStringSync(source);
  stdout.writeln('Wrote $_output (${files.length} files).');
}

/// The repo root: derived from this script's location, else found by walking
/// up from the current directory.
Directory _repoRoot() {
  Directory? fromDir(Directory start) {
    var d = start.absolute;
    while (true) {
      if (Directory('${d.path}/$_shellDir').existsSync() &&
          File('${d.path}/$_output').parent.existsSync()) {
        return d;
      }
      final parent = d.parent;
      if (parent.path == d.path) return null;
      d = parent;
    }
  }

  if (Platform.script.scheme == 'file') {
    final found = fromDir(File.fromUri(Platform.script).parent);
    if (found != null) return found;
  }
  final found = fromDir(Directory.current);
  if (found == null) {
    stderr.writeln('error: could not locate the repo root (apps/perch_shell).');
    exit(1);
  }
  return found;
}
