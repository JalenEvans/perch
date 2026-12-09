import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'common.dart';
import 'device_label.dart';
import 'host_env.dart';
import 'protocol/protocol.dart';
import 'quiet_phone.dart';
import 'serve/serve.dart';

/// Draws a QR code of `data` as text (`renderQr` of `serve/qr.dart`).
typedef QrRenderer = String Function(String data, {bool ansi});

/// The default device port of `perch serve`.
const int defaultServePort = 8787;

/// How long a phone running the app may be silent before `perch serve` asks
/// to bring the app to the front (it polls well within this when in front).
const Duration _quietAfter = Duration(seconds: 30);

/// Builds the parser for `perch serve`.
ArgParser buildServeParser() => ArgParser()
  ..addOption(
    'host',
    help: 'The address phones reach this computer on (it goes into the QR '
        'code). Default: the LAN address of this computer.',
  )
  ..addOption(
    'port',
    help: 'The port phones connect to (0: any free port).',
    defaultsTo: '$defaultServePort',
  )
  ..addFlag(
    'forget-devices',
    negatable: false,
    help: 'Forget the phones paired before (they must pair again).',
  );

/// Usage text for `perch serve`.
String serveUsage(ArgParser parser) => '''
Usage: perch serve [--host <address>] [--port <n>] [--forget-devices]

Serves Flutter apps to Perch on phones over Wi-Fi. Leave it running; open
Perch on the phone and scan the QR code it shows, then use
`flutter run -d perch-wifi` (see `perch setup --wifi`).

Options:
${parser.usage}''';

/// Runs `perch serve` with already-parsed [results] until [terminate]
/// completes (exit 130).
///
/// Prints the banner (landing URL, code, QR code) and then a line per event
/// of the paired phones, looked at every [statusInterval]. Throws
/// [UsageException] for bad usage.
Future<int> runServe(
  ArgResults results, {
  required ArgParser parser,
  required StringSink out,
  required StringSink err,
  required Map<String, String> environment,
  required String operatingSystem,
  required Future<void>? terminate,
  required DateTime Function() clock,
  required Duration statusInterval,
  required Future<List<LanInterface>> Function() networkInterfaces,
  required QrRenderer renderQr,
  required bool stdoutIsTerminal,
  Random? random,
}) async {
  final usage = serveUsage(parser);
  if (results.rest.isNotEmpty) {
    throw UsageException(
      'serve takes no arguments, got "${results.rest.join(' ')}".',
      usage,
    );
  }
  final portText = (results['port'] as String).trim();
  final port =
      RegExp(r'^[0-9]{1,5}$').hasMatch(portText) ? int.parse(portText) : null;
  if (port == null || port > 65535) {
    throw UsageException(
      '--port must be a number from 0 to 65535 (0: any free port), got '
      '"$portText".',
      usage,
    );
  }

  final String host;
  try {
    host = await resolveServeHost(
      override: results['host'] as String?,
      interfaces: networkInterfaces,
    );
  } on ArgumentError {
    throw UsageException(
      '--host must be an address phones can reach (such as 192.168.1.20), '
      'not "${results['host']}".',
      usage,
    );
  } on ServeException catch (e) {
    err.writeln(e.message);
    return exitProblem;
  }

  final String statePath;
  try {
    statePath = serveStatePath(
      environment: environment,
      operatingSystem: operatingSystem,
    );
  } on ServeException catch (e) {
    err.writeln(e.message);
    return exitProblem;
  }

  // Same home as serve.json, so it can't fail here.
  final devicesPath = serveDevicesPath(
    environment: environment,
    operatingSystem: operatingSystem,
  );
  var forgotten = false;
  if (results['forget-devices'] as bool) {
    final file = File(devicesPath);
    try {
      if (file.existsSync()) {
        file.deleteSync();
        forgotten = true;
      }
    } on FileSystemException catch (e) {
      err.writeln('Could not delete $devicesPath: '
          '${e.osError?.message ?? e.message}.');
      return exitProblem;
    }
  }

  final config = PerchServeConfig(
    host: host,
    port: port,
    stateFile: statePath,
    devicesFile: devicesPath,
    clock: clock,
    random: random,
  );
  final server = PerchServer(config);
  try {
    await server.start();
  } on ServeException catch (e) {
    err.writeln(e.message);
    return exitProblem;
  }

  // Colors only for a terminal that wants them (https://no-color.org).
  final noColor = envValue(
        environment,
        'NO_COLOR',
        operatingSystem: operatingSystem,
      ) !=
      null;
  final ansi = stdoutIsTerminal && !noColor;

  try {
    out
      ..writeln(
          'perch serve is running on http://${server.host}:${server.port}')
      ..writeln('Press Ctrl-C to stop.');
    if (forgotten) {
      out.writeln('Forgot the remembered phones: each must pair again.');
    }
    var code = server.currentPairingCode;
    var codeShownAt = clock();
    void banner() {
      final url = server.landingUrl;
      out
        ..writeln()
        ..writeln('To connect a phone, scan this QR code with its camera:')
        ..writeln()
        ..writeln(renderQr(url, ansi: ansi))
        ..writeln()
        ..writeln('or open it in the phone\'s browser:')
        ..writeln(url)
        ..writeln(
          'or type the code ${formatPairingCode(code)} in Perch '
          '(host ${server.host}, port ${server.port}).',
        )
        ..writeln();
    }

    banner();

    // The phones of earlier runs: named once, never "paired" again.
    final remembered = server.pairedDevices;
    if (remembered.isNotEmpty) {
      final now = clock();
      out.writeln('Remembered phones: '
          '${remembered.map((d) => deviceLabel(
                model: d.info.model,
                shellVersionName: d.info.shellVersionName,
                appId: d.appId,
                lastSeen: d.lastSeen,
                now: now,
              )).join(', ')}');
      // Phones paired with another address of this computer (DHCP gave it a
      // new one) keep calling the old one: say so once.
      final here = config.host;
      final old = remembered
          .map((d) => d.pairedHost)
          .whereType<String>()
          .where((h) => h != here)
          .toSet()
          .toList()
        ..sort();
      if (old.isNotEmpty) {
        out.writeln('Remembered phones paired with ${old.join(', ')}; this '
            'computer is now $here: scan the new QR code on each phone.');
      }
    }

    final ttl = config.pairingTtl;
    // Every successful pairing of this run, a phone pairing again included.
    var known = server.pairedModels.length;
    var seenLocks = server.pairingLockCount;
    // Per phone, by its devices-file id: two phones of one model are two.
    final shown = <String, String>{};
    final quiet = QuietPhoneWatch(_quietAfter);
    final stop = terminate ?? Completer<void>().future;
    var stopping = false;
    unawaited(stop.then((_) => stopping = true));

    while (!stopping) {
      await Future.any(<Future<void>>[
        Future<void>.delayed(statusInterval),
        stop,
      ]);
      if (stopping) break;

      final paired = server.pairedModels;
      for (; known < paired.length; known++) {
        out.writeln('Phone paired: ${sanitizeForTerminal(paired[known])}');
      }
      final devices = server.pairedDevices;
      for (final device in devices) {
        final status = device.status;
        if (status == null) {
          // No status yet (or a phone that paired again): its next one is new.
          shown.remove(device.id);
          continue;
        }
        final message = status.message;
        // The model and message are the phone's text.
        final line = '${sanitizeForTerminal(device.info.model)}: '
            '${status.state.name}'
            '${message == null || message.isEmpty ? '' : ' - ${sanitizeForTerminal(message)}'}';
        if (shown[device.id] != line) {
          shown[device.id] = line;
          out.writeln(line);
        }
      }
      // A phone running the app that went quiet: one line per lapse.
      final now = clock();
      for (final device in devices) {
        final status = device.status;
        quiet
            .check(
              device.id,
              model: device.info.model,
              running: status != null &&
                  status.state == DeviceState.running &&
                  status.vmServiceUri != null,
              lastSeen: device.lastSeen,
              now: now,
            )
            .forEach(out.writeln);
      }

      // Five wrong codes locked pairing: say so once, with when it reopens,
      // and show a fresh code (it pairs once the cooldown is over).
      final locks = server.pairingLockCount;
      if (locks < seenLocks) seenLocks = locks; // a pairing reset the count
      if (locks > seenLocks) {
        seenLocks = locks;
        final reopensAt = server.pairingReopensAt;
        final left =
            reopensAt == null ? Duration.zero : reopensAt.difference(clock());
        out.writeln('Pairing is locked after ${config.maxPairingAttempts} '
            'wrong codes; a new code is shown below (pairing reopens in '
            '${formatCooldown(left)})');
        code = server.issuePairingCode();
        codeShownAt = clock();
        banner();
      } else if (server.currentPairingCode != code) {
        // A pairing used the code up: the full banner, for the next phone.
        code = server.currentPairingCode;
        codeShownAt = clock();
        banner();
      } else if (clock().difference(codeShownAt) >= ttl) {
        // The code expired unused: one quiet line, not the whole banner.
        code = server.issuePairingCode();
        codeShownAt = clock();
        out.writeln('New pairing code: ${formatPairingCode(code)} '
            '(${server.landingUrl})');
      }
    }
    out.writeln('Stopping perch serve.');
    return exitCancelled;
  } finally {
    await server.close();
  }
}
