/// Command-line tool for Perch.
library perch_cli;

import 'dart:io';
import 'dart:math' show Random;

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'src/adb_path.dart' show resolveAdbExecutable;
import 'src/android.dart';
import 'src/common.dart';
import 'src/doctor.dart';
import 'src/embed.dart';
import 'src/loader_template.g.dart';
import 'src/process_launch.dart' show startProcess;
import 'src/sdk.dart' show FileReader;
import 'src/serve/qr.dart' as qr;
import 'src/serve/serve.dart' show LanInterface, systemLanInterfaces;
import 'src/serve_command.dart';
import 'src/setup.dart';
import 'src/shell_build.dart';
import 'src/shell_template.g.dart';
import 'src/wifi.dart';

export 'src/android.dart'
    show
        kAppKernelPath,
        kForwardReadyMarker,
        kShellActivity,
        kShellPackage,
        adbArgs,
        assetEntriesToPush,
        isLongRunningCommand,
        stagingPath;
export 'src/adb_parse.dart'
    show AdbDevice, AdbVersionInfo, parseAdbDevices, parseAdbVersion;
export 'src/android_ids.dart'
    show resolveApplicationId, resolveLauncherActivity;
export 'src/doctor.dart'
    show CheckStatus, DoctorCheck, checkAdbDevices, customDevicesConfigPath;
export 'src/build_hooks.dart'
    show
        buildHooksHint,
        buildHooksSummary,
        flutterBreaksBuildHooks,
        packagesWithBuildHooks;
export 'src/common.dart' show ProcessRunner, ProcessStarter;
export 'src/device_label.dart' show deviceLabel, sanitizeForTerminal;
export 'src/serve/serve.dart' show formatCooldown;
export 'src/jdk.dart'
    show
        findJdk17,
        gradleWrapperNeedsJdk17,
        parseGradleVersion,
        templateNeedsJdk17;
export 'src/logcat.dart' show stripLogcatPrefix;
export 'src/manifest.dart'
    show
        ManifestException,
        addLoaderProvider,
        addWifiLoaderEntries,
        manifestAdditions,
        mergeProjectManifest,
        projectOnlyManifestEntries;
export 'src/plugins.dart'
    show
        AndroidPlugin,
        LockedPackage,
        PinnedPlugin,
        PluginPinException,
        parseAndroidPlugins,
        parsePubspecLock,
        pinPlugins,
        pluginFingerprint,
        projectId;
export 'src/project_shell.dart'
    show
        ActivityRewrite,
        NativeFingerprint,
        changedSources,
        UnsupportedUse,
        computeNativeFingerprint,
        findDeferredComponents,
        isExcludedFromProjectCopy,
        kPerchFlutterActivity,
        kPerchFlutterFragmentActivity,
        rewriteActivitySuperclass;
export 'src/pubspec_paths.dart'
    show absolutizeLockPaths, absolutizePubspecPaths, generateShellPubspec;
export 'src/shell_choice.dart'
    show
        ShellChoice,
        ShellKind,
        ShellPreference,
        ShellReason,
        chooseShell,
        kProjectShellPluginNames,
        parseShellPreference;
export 'src/shell_version.dart'
    show
        ProjectBuildId,
        ShellBuildId,
        parseProjectBuildId,
        parseShellBuildId,
        parseShellVersionName;
export 'src/loader_template.g.dart' show kLoaderTemplate;
export 'src/embed.dart' show decodeShellTemplate, generateShellTemplateSource;
export 'src/patch.dart'
    show
        PatchException,
        builtInKotlinDisabled,
        capGradleJvmArgs,
        patchApplyKotlinToLibraries,
        patchApplicationId,
        patchLauncherIntent,
        patchManifestLabel,
        patchNetworkStatePermission,
        patchMinSdk,
        patchNamespace,
        setGradleJavaHome;
export 'src/sdk.dart'
    show
        FileReader,
        FlutterSdkInfo,
        SdkDetectionException,
        locateFlutterRoot,
        readFlutterSdk;
export 'src/setup.dart'
    show defaultPerchCommand, perchCustomDeviceJson, perchWifiCustomDeviceJson;
// isStrictlyInside is exported for tests only; it isn't supported API.
export 'src/shell_build.dart' show BuildRunner, BuildStarter, isStrictlyInside;
export 'src/template_hash.dart'
    show kShellRecipeVersion, shellBuildKey, shellTemplateHash;
export 'src/vm_service.dart' show parseVmServiceLine;

/// The version of the `perch` CLI.
const String perchVersion = '0.2.0';

const Duration _defaultBannerTimeout = Duration(seconds: 60);
const Duration _defaultPidPollInterval = Duration(milliseconds: 250);
const Duration _defaultPidTimeout = Duration(seconds: 10);
const Duration _defaultLockPollInterval = Duration(seconds: 1);
const Duration _defaultLockTimeout = Duration(minutes: 15);
const Duration _defaultLockHeartbeatInterval = Duration(seconds: 30);
const Duration _defaultLockStaleAfter = Duration(minutes: 2);
const Duration _defaultCancelGracePeriod = Duration(seconds: 10);
const Duration _defaultOutputDrainTimeout = Duration(seconds: 2);
const Duration _defaultDoctorTimeout = Duration(seconds: 30);
const Duration _defaultWifiRunTimeout = Duration(seconds: 120);
const Duration _defaultWifiFreshness = Duration(seconds: 30);
const Duration _defaultServeStatusInterval = Duration(seconds: 1);

/// Runs the `perch` CLI with [args] and returns the process exit code.
///
/// Returns 0 on success, 64 on a usage error and 1 on a runtime problem.
/// Never calls `exit()`; all output goes to [out] and [err].
///
/// [runner] runs short commands (adb, flutter). [starter] starts the
/// long-running `adb logcat` for `android run`; it defaults to
/// [Process.start]. Long-running commands (`android run`, `android forward`)
/// finish cleanly when [terminate] completes; without it, `android forward`
/// returns as soon as the forward is in place.
///
/// `android run` polls `pidof` every [pidPollInterval] (250 ms when null) for
/// up to [pidTimeout] (10 seconds) until the shell process exists, then exits
/// 1 if the shell prints no VM service banner within [bannerTimeout] (60
/// seconds). `android install` stages through a device path keyed by
/// [hostPid] (this process's pid when null).
///
/// `shell build`, and `android install` when the installed shell doesn't
/// match the project's SDK, run `flutter create`/`flutter build` through
/// [buildRunner] (default: [Process.run]). They read `FLUTTER_ROOT` and the
/// home directory from [environment] (default: empty; bin/perch.dart passes
/// the process environment), cache
/// shells under [cacheRoot] (default: `<home>/.perch/shells`) and overlay
/// [shellTemplate] (default: the template embedded in perch). A build holds
/// `<cacheRoot>/.lock`, refreshing its heartbeat every
/// [lockHeartbeatInterval] (30 seconds); another perch polls a held lock
/// every [lockPollInterval] (1 second) for up to [lockTimeout] (15 minutes)
/// and takes it over once its heartbeat is older than [lockStaleAfter] (2
/// minutes). [clock] (default: [DateTime.now]) times the lock.
///
/// [projectDir] (default: [Directory.current]) is the Flutter project whose
/// plugins, manifest and Android sources pick and shape the shell;
/// `shell build --project` overrides it. A project shell build injects
/// [loaderTemplate] (Java file name -> source; default: the embedded
/// [kLoaderTemplate]) into the copy of the project it builds.
///
/// `prepare` starts its `flutter build apk` with [buildStarter] (default:
/// [Process.start]) to stream the output live. [terminate] cancels a build
/// (exit 130): while waiting on the cache lock, between steps, or by
/// sending the streamed build SIGINT and, after [cancelGracePeriod] (10
/// seconds), SIGKILL; its output is then forwarded for at most
/// [outputDrainTimeout] (2 seconds). A captured step (`flutter create`,
/// `pub get`) that fails after termination was requested counts as
/// cancelled, not failed. `doctor` gives each command [doctorTimeout] (30
/// seconds) before reporting it as hanging. `setup` derives the default
/// perch command from
/// [resolvedExecutable] (default: [Platform.resolvedExecutable]).
///
/// The host's file system goes through [readFile], [fileExists] and
/// [listDir] (entry names of a directory) where perch looks around: the
/// doctor, the JDK 17 search and finding adb (`resolveAdbExecutable`,
/// resolved once; every adb call, runner or starter, runs it). A project
/// copy makes its symbolic links with [linkCreator] (when that fails, it
/// copies what the link points to), and the cache lock's heartbeat writes
/// with [lockWriter] (retried up to 3 times). `doctor` follows symbolic
/// links with [resolveLinks] (the real path; on any error the path itself)
/// before comparing the adb on the PATH with perch's. All default to the
/// real file system.
///
/// `serve` runs a `perch serve` on `--host` (default: the LAN address among
/// [networkInterfaces], default the machine's) until [terminate] completes;
/// it draws its QR code with [renderQr] (default: the real one), in ANSI
/// colors when [stdoutIsTerminal] (default: `stdout.hasTerminal`) and
/// `NO_COLOR` is unset or empty, takes codes and tokens from [random]
/// (default: `Random.secure()`) and looks at the phones every
/// [serveStatusInterval] (1 second). `wifi run` waits [wifiRunTimeout] (120
/// seconds) for a phone; `wifi ping` wants a status no older than
/// [wifiFreshness] (30 seconds) by [clock].
Future<int> run(
  List<String> args, {
  required ProcessRunner runner,
  required StringSink out,
  required StringSink err,
  required String operatingSystem,
  ProcessStarter? starter,
  Future<void>? terminate,
  Duration? bannerTimeout,
  int? hostPid,
  Duration? pidPollInterval,
  Duration? pidTimeout,
  BuildRunner? buildRunner,
  Map<String, String> environment = const <String, String>{},
  String? cacheRoot,
  Map<String, String>? shellTemplate,
  DateTime Function()? clock,
  Duration? lockPollInterval,
  Duration? lockTimeout,
  Duration? lockHeartbeatInterval,
  Duration? lockStaleAfter,
  String? projectDir,
  Map<String, String>? loaderTemplate,
  BuildStarter? buildStarter,
  String? resolvedExecutable,
  FileReader? readFile,
  bool Function(String path)? fileExists,
  Duration? cancelGracePeriod,
  Duration? doctorTimeout,
  Duration? outputDrainTimeout,
  List<String> Function(String directory)? listDir,
  void Function(String path, String target)? linkCreator,
  void Function(String path, String content)? lockWriter,
  String Function(String path)? resolveLinks,
  Duration? wifiRunTimeout,
  Duration? wifiFreshness,
  Duration? serveStatusInterval,
  String Function(String data, {bool ansi})? renderQr,
  bool? stdoutIsTerminal,
  Future<List<LanInterface>> Function()? networkInterfaces,
  Random? random,
}) async {
  final androidParser = buildAndroidParser();
  final setupParser = buildSetupParser();
  final shellParser = buildShellParser();
  final prepareParser = buildShellBuildParser();
  final serveParser = buildServeParser();
  final wifiParser = buildWifiParser();
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.')
    ..addFlag('version', negatable: false, help: 'Print the perch version.')
    ..addCommand('doctor')
    ..addCommand('android', androidParser)
    ..addCommand('setup', setupParser)
    ..addCommand('shell', shellParser)
    ..addCommand('prepare', prepareParser)
    ..addCommand('serve', serveParser)
    ..addCommand('wifi', wifiParser);
  final usage = _usage(parser);

  // The caller's environment (bin/perch.dart passes the process's); the
  // library never reads the process environment itself.
  final env = environment;
  final exists = fileExists ?? _fileExists;
  final reader = readFile ?? _readFile;

  // adb is resolved once, and every adb call (the runner's and the
  // starter's, whichever command makes it) runs that one.
  final adb = resolveAdbExecutable(
    environment: env,
    operatingSystem: operatingSystem,
    fileExists: exists,
  );
  Future<ProcessResult> adbRunner(String executable, List<String> args) =>
      runner(executable == 'adb' ? adb : executable, args);
  final baseStarter = starter ?? Process.start;
  Future<Process> adbStarter(String executable, List<String> args) =>
      baseStarter(executable == 'adb' ? adb : executable, args);

  final host = ShellHost(
    buildStarter: buildStarter ?? startProcess,
    terminate: terminate,
    cancelGracePeriod: cancelGracePeriod ?? _defaultCancelGracePeriod,
    outputDrainTimeout: outputDrainTimeout ?? _defaultOutputDrainTimeout,
    adb: adb,
    readFile: readFile,
    fileExists: fileExists,
    listDir: listDir,
    linkCreator: linkCreator,
    lockWriter: lockWriter,
    runner: adbRunner,
    buildRunner: buildRunner ?? _processRunBuild,
    environment: env,
    cacheRoot: cacheRoot,
    operatingSystem: operatingSystem,
    loadShellTemplate: () =>
        shellTemplate ?? decodeShellTemplate(kShellTemplate),
    out: out,
    err: err,
    hostPid: hostPid ?? pid,
    clock: clock ?? DateTime.now,
    lockPollInterval: lockPollInterval ?? _defaultLockPollInterval,
    lockTimeout: lockTimeout ?? _defaultLockTimeout,
    lockHeartbeatInterval:
        lockHeartbeatInterval ?? _defaultLockHeartbeatInterval,
    lockStaleAfter: lockStaleAfter ?? _defaultLockStaleAfter,
    projectDir: projectDir ?? Directory.current.path,
    loadLoaderTemplate: () => loaderTemplate ?? kLoaderTemplate,
  );

  try {
    final ArgResults results;
    try {
      results = parser.parse(args);
    } on FormatException catch (e) {
      throw UsageException(e.message, usage);
    }

    if (results['help'] as bool) {
      out.writeln(usage);
      return exitOk;
    }
    if (results['version'] as bool) {
      out.writeln('perch $perchVersion');
      return exitOk;
    }

    final command = results.command;
    if (command == null) {
      if (results.rest.isNotEmpty) {
        throw UsageException(
          'Could not find a command named "${results.rest.first}".',
          usage,
        );
      }
      out.writeln(usage);
      return exitOk;
    }

    switch (command.name) {
      case 'android':
        return await runAndroid(
          command,
          parser: androidParser,
          runner: adbRunner,
          starter: adbStarter,
          out: out,
          err: err,
          terminate: terminate,
          bannerTimeout: bannerTimeout ?? _defaultBannerTimeout,
          hostPid: hostPid ?? pid,
          pidPollInterval: pidPollInterval ?? _defaultPidPollInterval,
          pidTimeout: pidTimeout ?? _defaultPidTimeout,
          host: host,
        );
      case 'shell':
        return await runShell(command, parser: shellParser, host: host);
      case 'prepare':
        return await runPrepare(command, parser: prepareParser, host: host);
      case 'serve':
        return await runServe(
          command,
          parser: serveParser,
          out: out,
          err: err,
          environment: env,
          operatingSystem: operatingSystem,
          terminate: terminate,
          clock: clock ?? DateTime.now,
          statusInterval: serveStatusInterval ?? _defaultServeStatusInterval,
          networkInterfaces: networkInterfaces ?? systemLanInterfaces,
          renderQr: renderQr ?? qr.renderQr,
          stdoutIsTerminal: stdoutIsTerminal ?? stdout.hasTerminal,
          random: random,
        );
      case 'wifi':
        return await runWifi(
          command,
          parser: wifiParser,
          host: host,
          out: out,
          err: err,
          clock: clock ?? DateTime.now,
          terminate: terminate,
          runTimeout: wifiRunTimeout ?? _defaultWifiRunTimeout,
          freshness: wifiFreshness ?? _defaultWifiFreshness,
        );
      case 'setup':
        return await runSetup(
          command,
          parser: setupParser,
          runner: runner,
          out: out,
          err: err,
          resolvedExecutable: resolvedExecutable ?? Platform.resolvedExecutable,
          os: operatingSystem,
          environment: env,
          projectDir: host.projectDir,
          readFile: reader,
          fileExists: exists,
        );
      default: // doctor
        if (command.rest.isNotEmpty) {
          throw UsageException(
            'The doctor command takes no arguments, '
            'got "${command.rest.join(' ')}".',
            usage,
          );
        }
        return await runDoctor(
          runner: adbRunner,
          out: out,
          err: err,
          os: operatingSystem,
          environment: env,
          projectDir: host.projectDir,
          readFile: reader,
          fileExists: exists,
          listDir: listDir,
          adb: adb,
          resolveLinks: resolveLinks,
          timeout: doctorTimeout ?? _defaultDoctorTimeout,
        );
    }
  } on UsageException catch (e) {
    err
      ..writeln(e.message)
      ..writeln()
      ..writeln(e.usage);
    return exitUsage;
  }
}

String _usage(ArgParser parser) => '''
Perch: wireless dev client for Flutter.

Usage: perch <command> [options]

Commands:
  doctor    Check that the host environment is ready for Perch.
  android   adb-backed commands the Flutter tool runs for the Perch device.
  setup     Register Perch as a Flutter custom device.
  shell     Build the Perch shell APK for a Flutter SDK.
  prepare   Build the shell for the project ahead of `flutter run`, with
            live build output.
  serve     Serve apps to Perch on phones over Wi-Fi (shows a QR code to
            pair a phone).
  wifi      Wi-Fi commands the Flutter tool runs for the perch-wifi device.

Options:
${parser.usage}''';

String? _readFile(String path) {
  try {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  } on FileSystemException {
    return null;
  }
}

bool _fileExists(String path) =>
    FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;

Future<ProcessResult> _processRunBuild(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
}) =>
    Process.run(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
