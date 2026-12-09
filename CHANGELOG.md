# Changelog

## 0.2.0

### Features

- Wi-Fi mode for the project shell: apps with their own native code run with
  `flutter run -d perch-wifi`, after one adb install. The app module must compile
  Kotlin; Java-only apps stay on adb.
- A Perch-branded shake menu in project shells running a Wi-Fi project: Restart
  project, Run the app's own build, Disconnect.
- The `perch serve` landing page offers "Open <app>" to pair your own app.
- Builds are published for a shell kind (generic or project), so only phones with
  the matching build run them.
- When a running phone goes quiet, perch says to bring the app to the front, and
  to run `flutter run` again if it stopped.
- Remembered phones are labelled with their app and shell kind.

### Changes

- One `perch-wifi` device serves all projects: `perch setup --wifi` takes no
  `--shell` (it is chosen per project), and `--flavor` is saved per project.

### API changes

For library users of `perch_cli` (the `perch` command is unaffected):

- `run()`'s `environment` now defaults to an empty map. The `perch` executable
  passes the process environment.
- `PerchServeConfig.devicesFile` now defaults to none (no file) instead of
  `~/.perch/serve-devices.json`.

## 0.1.1

### Fixes

- `perch prepare` and the Wi-Fi shell no longer fail on projects that depend on
  `integration_test` (or another Flutter SDK plugin): `sdk: flutter` plugins are
  now pinned in the generic shell.

## 0.1.0

Initial release.

### Features

- Wireless dev loop for Flutter on Android 11 (API 30)+: `flutter run -d perch`
  with hot reload and hot restart, app `print()` output and engine logs in the
  `flutter run` console.
- Works with Flutter 3.10 and newer (verified on 3.10.6, 3.29.3 and 3.50.0). The
  shell is built on demand with your project's own SDK and cached in
  `~/.perch/shells`.
- Two shells:
  - **Generic shell**: shared per Flutter engine and plugin set; compiles your
    project's native Android plugins and merges their permissions, queries and
    meta-data.
  - **Project shell**: a debug build of a copy of your app (your
    `applicationId`, activity, native code and manifest) with the Perch loader
    injected, chosen automatically when the generic shell can't carry your
    project. Your source tree is never modified.
- Product flavors for the project shell (`--flavor`), and `--shell
  generic|project|auto` to override the automatic choice.
- Project assets and fonts, served from the pushed `flutter_assets`.
- Commands: `perch setup` (registers the Flutter custom device), `perch doctor`
  (PASS/WARN/FAIL checks with fix hints), `perch prepare` (builds the shell up
  front with live progress) and `perch shell build`.
- USB and wireless adb, including physical devices.
- macOS, Linux and Windows hosts. Automatic JDK 17 selection for older Gradle,
  and adb discovery beyond the `PATH`.
- The Perch Dev Client app: logo, splash and an idle "listening" animation while
  it waits for a connection.
- Wi-Fi mode: install the shell once over adb, then `perch serve` (prints a QR
  code, a URL and a 6-character code) and `perch setup --wifi` to register the
  `perch-wifi` device. `flutter run -d perch-wifi` syncs the build over Wi-Fi, the
  shell restarts into it, and hot reload and hot restart work over Wi-Fi.
- A launcher in the Perch app: pair by QR code or typed code, a list of recent
  projects and settings. Shake the phone for a dev menu (Back to Perch, Restart
  project, Disconnect).

### Known limitations

- iOS isn't supported yet.
- Plugins that need Play Store services, v1 embedding, deferred components and
  pub workspaces aren't supported.
- Wi-Fi mode uses cleartext HTTP and the phone doesn't verify the laptop (server
  authentication is planned): use trusted networks only, and
  `perch serve --forget-devices` revokes paired phones.
- Device runs are verified on macOS; Linux and Windows are covered by tests and
  CI builds.
