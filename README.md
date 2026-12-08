# Perch

[![CI](https://github.com/JalenEvans/perch/actions/workflows/ci.yml/badge.svg)](https://github.com/JalenEvans/perch/actions/workflows/ci.yml)

Perch is an open-source, Expo Go-style dev client for Flutter. The **Perch Dev
Client** is a shell app that Perch builds with your project's own Flutter SDK
and installs on your Android device or emulator. Your Dart code then goes to it
over adb (USB or wireless) and runs with JIT, so you get hot reload and hot
restart without a native rebuild per change. iOS is planned.

> **Status:** 0.2.0, Android only. Hot reload and hot restart work on Android
> 11+ with Flutter 3.10+, over adb or Wi-Fi; iOS isn't supported yet. See the
> [changelog](CHANGELOG.md).

## Install

Download a `perch` binary from
[GitHub Releases](https://github.com/JalenEvans/perch/releases), or build it from
source. See the [getting started guide](docs/getting-started.md) for install
options (including the macOS and Windows first-run warnings), prerequisites,
wireless adb and troubleshooting.

## Layout

| Path | Purpose |
|------|---------|
| `packages/perch_protocol` | Planned wire protocol; not used yet, not published |
| `packages/perch_cli` | The `perch` command-line tool |
| `apps/perch_shell` | The Perch Dev Client app (Flutter) |
| `tool/check.dart` | Format, analyze and test against a given Flutter SDK version |

This is a monorepo of **standalone packages**, deliberately not a pub workspace
(workspaces need Dart 3.6+, and our floor is Dart 3.0). Lockfiles are not
committed.

## Supported range

- Android: Flutter 3.10+, Android 11 (API 30)+. Verified on an API 30 emulator
  with Flutter 3.10.6, 3.29.3 and 3.50.0; the native-patch check also passes on
  3.44.1. The shell is built on demand with your project's own SDK (see below).
- Dart packages (`perch_protocol`, `perch_cli`): verified on the same three
  Flutter versions (Dart 3.0+)
- Hosts: macOS, Linux and Windows. CI runs the full test suite on macOS, Linux
  and Windows × Flutter 3.10.6/3.29.3/3.50.0 and builds the generic shell on
  each OS (with 3.50.0); it has run green on all 12 jobs. Device runs
  (`flutter run -d perch`) are verified on macOS only (an emulator and a physical Galaxy). On Linux and Windows the host logic
  is covered by tests and CI builds, not yet by a device run.
- iOS 15+ is the target, but iOS isn't supported yet

## Try it (Android)

Verified on an API 30 emulator and on a physical Galaxy S-series phone (Android
17) over wireless adb.

1. Get a `perch` binary (see [Install](#install)).

2. Register the device:

   ```sh
   perch setup [--serial <adb-serial>]
   ```

   This enables Flutter's custom-devices feature and registers the `perch`
   device, pointing it at the running perch binary (`--perch-command <path>`
   overrides this). Running it again replaces the device instead of duplicating
   it. `perch setup --print` shows the JSON. To undo:
   `flutter custom-devices delete -d perch` and
   `flutter config --no-enable-custom-devices`.

3. Check your setup with `perch doctor`. It shows PASS/WARN/FAIL per check, with
   fix hints.

4. Optional: run `perch prepare` in your project to build the shell up front
   with live progress. Otherwise the first `flutter run -d perch` may look stuck
   for 1–2 minutes. Ctrl-C cancels a prepare cleanly.

5. In your project, run `flutter run -d perch`. Hot reload (`r`) and hot
   restart (`R`) work, and app `print()` output and engine logs appear in
   `flutter run` (logcat is scoped to the shell's process). `flutter run` prints
   the DevTools URL, but DevTools isn't verified yet.

The custom device calls `perch android ping|install|uninstall|run|forward` as its
hooks.

### How the shell is built

The shell is built on your machine with your project's own Flutter SDK, then
cached in `~/.perch/shells/<rev12>-<hash8>/` (safe to delete). The first build
per Flutter version takes about 1–2 minutes plus Gradle downloads.

`flutter run -d perch` detects the shell installed on the device (its
`versionName`, `<flutter-version>-perch-<engine-rev12>-t<template-hash8>`),
builds or reuses the matching shell, uninstalls the old one, installs the new
one, then pushes your kernel. A newer perch with changed shell code rebuilds and
replaces the shell automatically. `perch android install --no-auto-shell` opts
out.

The first `flutter run -d perch` for a new Flutter version may look stuck for
1–2 minutes while the shell builds (the install hook's output only shows on
failure). Run `perch prepare` first to see progress. To build the generic shell
for a specific SDK:

```sh
perch shell build [--flutter-root <sdk>] [--java-home <jdk>]
```

When the SDK's Android template uses Gradle < 8.4 (Flutter up to 3.24.1), the
build needs JDK 17 and picks it automatically. Precedence: `--java-home`, then
`PERCH_JAVA_HOME`, then auto-detect (macOS `/usr/libexec/java_home -F -v 17`;
elsewhere `JAVA_HOME_17_X64`, `JAVA_HOME_17_ARM64`, `JAVA_HOME_17`). Auto-detect
only accepts a home whose `release` file reports Java 17. If none is found,
perch warns and tries the default JDK.

The cache is safe for concurrent builds. The build holding
`~/.perch/shells/.lock` refreshes a heartbeat every 30 seconds; a lock whose
heartbeat is more than 2 minutes old (after Ctrl-C or a crash) is taken over,
and a waiting build gives up after 15 minutes. Older builds of the same engine
are pruned automatically. Legacy directories named
only by engine revision aren't pruned; delete them by hand.

Install also writes `files/perch/kernel.shell` on the device. The shell only
boots a pushed kernel stamped for its exact `versionName`.

### Assets and fonts

Project assets and fonts work: install pushes `flutter_assets` into the shell,
which serves them through Android's public `ResourcesLoader` (API 30). Hot reload
doesn't re-push assets, so after editing an asset mid-session, start a fresh
`flutter run`.

### Two shells

Verified: generic and project shells on Flutter 3.10.6, 3.29.3 and 3.50.0 (API 30
emulator).

- **Generic shell** (`dev.perch.shell`): shared per Flutter engine and plugin
  set. It compiles your project's native Android plugins and merges their
  permissions, queries and meta-data. Switching between projects clears its app
  data.
- **Project shell**: a debug build of a *copy* of your app (your
  `applicationId`, activity, native code, manifest and debug signing) with
  Perch's loader injected. Your source tree is never modified. It rebuilds only
  when native inputs change (`android/`, native plugin versions, engine, flavor)
  and says why ("Rebuilding project shell: changed android"); Dart and asset
  changes never rebuild it. It installs over your existing debug build with
  `adb install -r -d` and keeps the app's data. Perch never uninstalls your app;
  it only stops, with `adb uninstall <pkg>` instructions, when the signatures
  differ (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`).

**Automatic choice:** perch picks the project shell when it finds native code
beyond a trivial `MainActivity`, a `FlutterFragmentActivity`, a custom
`Application` or manifest components, identity/activity plugins (e.g.
`local_auth`, `google_sign_in`, `firebase_auth`), a `hook/` directory (native
assets), desugaring, flavors or manifest placeholders, or a manifest that
references your own resources or placeholders (e.g. a Maps key `@string/…` or
`${…}`). Otherwise it uses the generic shell. Override with
`perch setup --shell generic|project|auto` and `--flavor <name>`;
`--shell generic` skips those manifest entries with a warning.

Plugin support:

- **Works** (generic shell): common plugins with standard permissions.
- **Needs the project shell:** your own native code, identity/activity plugins,
  home widgets, native assets.
- **Not supported:** Play-Store-only services (`in_app_purchase`, Play
  Integrity), v1 embedding, Play Store deferred components and a custom
  `FlutterInjector.setInstance` (the project shell refuses with a clear
  message), FlutterEngines created in `Application.onCreate` (assets won't load
  from the overlay), and pub workspaces (clear error).

Known issue: if the install hook fails, `flutter run` keeps waiting (a Flutter
tool limitation). Read the error above it and press `q`.

### Over Wi-Fi

After one adb install (`flutter run -d perch`), you can go cable-free: register
the device with `perch setup --wifi`, run `perch serve` on the laptop (it prints
a QR code, a URL and a 6-character code), and scan the QR code with the phone's
camera. Perch restarts into the launcher and pairs. Then `flutter run -d
perch-wifi`: the build syncs over Wi-Fi, the shell restarts into it, and hot
reload and hot restart work. The launcher lists recent projects and has
settings. Once a project runs over Wi-Fi, shake the phone for a dev menu (Back to
Perch, Restart project, Disconnect). A project tied to a different shell shows
"Needs a different shell": run `flutter run -d perch` once from it.

Apps with their own native code work over Wi-Fi too, with the project shell:
your app pairs itself (Kotlin app module required). See
[the guide](docs/getting-started.md#apps-with-their-own-native-code).

**Security:** Wi-Fi mode uses cleartext HTTP on your network. The pairing code,
session token, your app's compiled code and the VM service URL (with its auth
code) are unencrypted, and the phone doesn't verify the laptop, so someone on
the same network could read the session or impersonate `perch serve` and push
code to the phone. Use trusted networks only, never public Wi-Fi. Run
`perch serve --forget-devices` to revoke all paired phones. Server
authentication is planned. Details, steps and troubleshooting are in the
[getting started guide](docs/getting-started.md#develop-over-wi-fi).

### Physical devices

USB and wireless adb both work (wireless verified on a Galaxy S-series phone with
Android 17). Pairing steps are in the
[getting started guide](docs/getting-started.md#wireless-adb).

### Host tools and Windows notes

**adb** is found in this order: `ANDROID_HOME`, `ANDROID_SDK_ROOT`, the OS's
default SDK (macOS `~/Library/Android/sdk`, Linux `~/Android/Sdk`, Windows
`%LOCALAPPDATA%\Android\Sdk`), then your `PATH`.

**JDK 17** (when a build needs it) is found in this order: `--java-home`,
`PERCH_JAVA_HOME`, then auto-detect. On macOS that is `java_home`, then Android
Studio's bundled JBR. On Linux and Windows it is `JAVA_HOME_17_X64`,
`JAVA_HOME_17_ARM64`, `JAVA_HOME_17`, then a scan (`/usr/lib/jvm`; Windows
`%ProgramFiles%` under Eclipse Adoptium, Microsoft, Zulu or Java), then Android
Studio's JBR. `perch doctor` shows which adb and JDK it uses, and warns when the adb on your
`PATH` differs from the one perch uses.

Windows:

- The shell cache is `%USERPROFILE%\.perch\shells`.
- Cancelling a build kills its whole process tree.
- Windows path-length limits can bite with deep usernames; enable long paths if
  a build fails on path length.
- Symlinks in a project are copied when Windows can't create links.

### Limitations

- adb is required (USB, wireless or emulator).
- Switching between projects on different Flutter versions reinstalls the shell
  each time.
- Use one adb device at a time, or pass `--serial` to `perch setup`.
- iOS isn't supported yet.

Recovery: if the shell shows a blank screen or crashes after a Flutter/shell
upgrade or a bad push, run `perch android uninstall` (or clear the shell's app
data). It also removes pushed assets. The pushed kernel survives
`adb install -r`.

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md). Requires [FVM](https://fvm.app). Each package must pass on Flutter 3.10.6,
3.29.3 and 3.50.0:

```sh
fvm install 3.10.6
(cd tool && dart pub get)   # once
dart run tool/check.dart 3.10.6
```

`check.dart` runs pub get, analyze and tests (plus a format check, only on Dart
3.7+). It finds the SDK from `--sdk <dir>`, else `FLUTTER_ROOT` if that is the
requested version, else under `FVM_CACHE_PATH` (default `$HOME/fvm`); on
Windows FVM uses `%LOCALAPPDATA%\fvm`, which is the default there.

It does not build native code. `dart run tool/verify_templates.dart [version...]`
checks that the shell's native patches still apply to, and that its Android
styles still match, each installed SDK's `flutter create` output.

The CLI embeds the shell's source as a template. After editing `apps/perch_shell`,
regenerate it (`check.dart` fails if it's stale):

```sh
cd packages/perch_cli && dart run tool/embed_shell.dart
```

## License

BSD 3-Clause. See [LICENSE](LICENSE).
