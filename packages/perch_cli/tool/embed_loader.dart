// Regenerates lib/src/loader_template.g.dart from apps/perch_loader.
//
// Usage (from packages/perch_cli):
//   dart run tool/embed_loader.dart           # write the file
//   dart run tool/embed_loader.dart --check   # exit 1 if the file is stale
import 'dart:io';

import 'package:perch_cli/perch_cli.dart' show generateShellTemplateSource;

const _output = 'packages/perch_cli/lib/src/loader_template.g.dart';
const _loaderDir = 'apps/perch_loader/java/dev/perch/loader';
// The dev menu's resources, embedded as `res/<type>/<name>`.
const _resDir = 'apps/perch_loader/res';
// The generic shell's Wi-Fi client, which the Kotlin loader files use.
const _wifiDir =
    'apps/perch_shell/android/app/src/main/kotlin/dev/perch/shell/wifi';

Future<void> main(List<String> args) async {
  final check = args.contains('--check');
  final unknown = args.where((a) => a != '--check').toList();
  if (unknown.isNotEmpty) {
    stderr.writeln('usage: dart run tool/embed_loader.dart [--check]');
    exit(64);
  }

  final root = _repoRoot();
  final loader = Directory('${root.path}/$_loaderDir');

  // File name -> source; the project build writes them into
  // android/app/src/debug/java/dev/perch/loader/.
  // Normalize line endings so a Windows autocrlf checkout embeds the same
  // bytes as a Unix one.
  String read(File f) => f.readAsStringSync().replaceAll('\r\n', '\n');

  // Plain names go to src/debug/java/dev/perch/loader/ (the Java loader, and
  // the Kotlin Wi-Fi loader for Kotlin apps); `shell/wifi/<name>` to
  // src/debug/java/dev/perch/shell/wifi/; `res/...` to src/debug/res/.
  final files = <String, String>{};
  for (final e in loader.listSync(followLinks: false)) {
    if (e is File && (e.path.endsWith('.java') || e.path.endsWith('.kt'))) {
      files[e.uri.pathSegments.last] = read(e);
    }
  }
  for (final e in Directory('${root.path}/$_wifiDir').listSync()) {
    if (e is File && e.path.endsWith('.kt')) {
      files['shell/wifi/${e.uri.pathSegments.last}'] = read(e);
    }
  }
  final resources = Directory('${root.path}/$_resDir')
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where((f) => f.path.endsWith('.xml'));
  for (final file in resources) {
    final segments = file.uri.pathSegments;
    files['res/${segments[segments.length - 2]}/${segments.last}'] = read(file);
  }
  if (files.isEmpty) {
    stderr.writeln('error: no .java files in ${loader.path}');
    exit(1);
  }

  // Reuse the shell template's encoding, then expose the decoded map.
  final encoded = generateShellTemplateSource(files);
  final literal = RegExp("'([A-Za-z0-9+/=]*)'").firstMatch(encoded)![1]!;
  final source = '// GENERATED FILE. Do not edit by hand.\n'
      '//\n'
      '// The Perch loader Java sources (file name -> source), injected into\n'
      '// project shell builds. Regenerate with:\n'
      '//   cd packages/perch_cli && dart run tool/embed_loader.dart\n'
      '\n'
      "import 'embed.dart';\n"
      '\n'
      '/// The embedded loader sources, file name -> Java source.\n'
      'final Map<String, String> kLoaderTemplate =\n'
      '    decodeShellTemplate(_encodedLoaderTemplate);\n'
      '\n'
      'const String _encodedLoaderTemplate =\n'
      "    '$literal';\n";
  final out = File('${root.path}/$_output');

  if (check) {
    if (!out.existsSync() ||
        out.readAsStringSync().replaceAll('\r\n', '\n') != source) {
      stderr.writeln(
        'error: $_output is out of date with $_loaderDir. '
        'Run: cd packages/perch_cli && dart run tool/embed_loader.dart',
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
      if (Directory('${d.path}/$_loaderDir').existsSync() &&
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
    stderr
        .writeln('error: could not locate the repo root (apps/perch_loader).');
    exit(1);
  }
  return found;
}
