import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

void main() {
  group('isLongRunningCommand', () {
    final longRunning = <List<String>>[
      <String>['android', 'run'],
      <String>['android', 'forward', '8100', '8101'],
      <String>['android', '--serial', 'emu-1', 'run'],
      <String>['android', '--serial=emu-1', 'run'],
      <String>['android', '--serial', 'emu-1', 'forward', '8100', '8101'],
      <String>['android', '--serial=emu-1', 'forward', '8100', '8101'],
      // A serial that is named like a subcommand is still just a value.
      <String>['android', '--serial', 'run', 'run'],
      <String>['android', '--serial=forward', 'forward', '1', '2'],
      // `perch prepare` streams a long build and handles Ctrl-C itself.
      <String>['prepare'],
      <String>['prepare', '--project', '/work/app'],
      <String>['prepare', '--shell', 'project', '--flavor', 'dev'],
      <String>['prepare', '--shell=project'],
    ];
    for (final args in longRunning) {
      test('$args is long running', () {
        expect(isLongRunningCommand(args), isTrue);
      });
    }

    final shortLived = <List<String>>[
      // Look-alikes of `prepare`, and the other build command.
      <String>['prepared'],
      <String>['prepare-shell'],
      <String>['shell', 'build'],
      <String>['shell', 'prepare'],
      <String>['android', 'prepare'],
      <String>['android', 'ping'],
      <String>['android', 'install', '/tmp/bundle'],
      <String>['android', 'uninstall'],
      <String>['android', '--serial', 'emu-1', 'ping'],
      <String>['android', '--serial=emu-1', 'install', '/tmp/bundle'],
      <String>['android', '--serial', 'emu-1', 'uninstall'],
      // A path that happens to be named like a subcommand.
      <String>['android', 'install', 'run'],
      <String>['android', 'install', 'forward'],
      // A serial named like a long-running subcommand, followed by ping.
      <String>['android', '--serial', 'run', 'ping'],
      <String>['setup'],
      <String>['setup', '--print'],
      <String>['doctor'],
      <String>['--version'],
      <String>['--help'],
      <String>[],
      <String>['bogus'],
      <String>['run'],
      <String>['forward'],
      <String>['android'],
      <String>['android', 'bogus'],
      <String>['android', '--serial'],
      <String>['android', '--serial', 'emu-1'],
      <String>['android', '--serial=emu-1'],
    ];
    for (final args in shortLived) {
      test('$args is not long running', () {
        expect(isLongRunningCommand(args), isFalse);
      });
    }
  });
}
