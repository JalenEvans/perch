# Getting started with Perch

Perch lets you run a Flutter app on an Android device with `flutter run -d perch`:
hot reload and hot restart, no native rebuild per change.

## Prerequisites

- Flutter 3.10 or newer, on your `PATH`.
- An Android 11 (API 30)+ device or emulator, visible in `adb devices`.
- `adb` (Android SDK platform-tools).
- JDK 17, only when your SDK's Android template uses Gradle older than 8.4
  (Flutter up to 3.24.1). Perch finds one automatically; see
  [Troubleshooting](#troubleshooting).

## Install perch

Pick one.

**GitHub Release binary.** From
[GitHub Releases](https://github.com/JalenEvans/perch/releases):

1. **Download** the archive for your OS and the `SHA256SUMS` file:
   `perch-<version>-macos-arm64.tar.gz`, `-macos-x64.tar.gz`,
   `-linux-x64.tar.gz`, `-linux-arm64.tar.gz` or `-windows-x64.zip`.
2. **Verify** it (run in the download folder):
   - macOS: `shasum -a 256 -c SHA256SUMS --ignore-missing`
   - Linux: `sha256sum -c SHA256SUMS --ignore-missing`
   - Windows (PowerShell): `Get-FileHash .\perch-<version>-windows-x64.zip` and
     compare the hash with the matching line in `SHA256SUMS`.
3. **Extract** it. Each archive holds a folder
   `perch-<version>-<os>-<arch>/` with `perch` (`perch.exe` on Windows).
4. **Put it on your `PATH`**, e.g. move `perch` to a directory already on it, or
   add the extracted folder to `PATH`.

- macOS blocks downloaded binaries (Gatekeeper). Clear the quarantine flag once:
  `xattr -d com.apple.quarantine ./perch`
- Windows SmartScreen may warn. Choose "More info" → "Run anyway", or run
  `Unblock-File .\perch.exe` in PowerShell.

**From pub**, once published: `dart pub global activate perch_cli`.

**From source:**

```sh
git clone https://github.com/JalenEvans/perch
cd perch
(cd packages/perch_cli && dart pub get)
dart compile exe packages/perch_cli/bin/perch.dart -o <dir>/perch
# or, to get `perch` on your PATH via pub:
dart pub global activate --source path packages/perch_cli
```

## Set up

1. Check your environment:

   ```sh
   perch doctor
   ```

   Each check prints PASS, WARN or FAIL, with a `Fix:` line for the last two.

2. Register the device with Flutter:

   ```sh
   perch setup [--serial <adb-serial>]
   ```

   It enables custom devices and registers `perch`, pointing at the running
   perch binary. Running it again replaces the entry. Use `--serial` when more
   than one device is attached. To undo: `flutter custom-devices delete -d perch`
   and `flutter config --no-enable-custom-devices`.

3. Optional, in your project:

   ```sh
   perch prepare
   ```

   Builds the shell up front with live progress. Without it, the first
   `flutter run -d perch` for a Flutter version may look idle for 1–2 minutes
   while the shell builds. Ctrl-C cancels cleanly.

4. Run your app:

   ```sh
   flutter run -d perch
   ```

   Press `r` to hot reload and `R` to hot restart. Editing an asset mid-session
   needs a fresh `flutter run` (hot reload doesn't re-push assets).

## Generic vs project shell

Perch picks the shell for you:

- **Generic shell** (`dev.perch.shell`): shared per Flutter engine and plugin
  set. Covers pure-Dart apps and common plugins. Switching projects clears its
  app data.
- **Project shell**: a debug build of a copy of your app (your `applicationId`,
  activity, native code, manifest, debug signing) with Perch's loader injected.
  Chosen when perch finds native code beyond a trivial `MainActivity`, a
  `FlutterFragmentActivity`, a custom `Application` or manifest components,
  identity/activity plugins (`local_auth`, `google_sign_in`, `firebase_auth`, …),
  a `hook/` directory, desugaring, flavors, or manifest placeholders/resources.
  It rebuilds only when native inputs change and says why.

Override with `perch setup --shell generic|project|auto` and
`--flavor <name>` (project shell).

## Wireless adb

1. Enable Wireless debugging in the phone's Developer options.
2. Pair once: `adb pair <ip>:<port> <code>`.
3. The device then appears as `adb-<id>._adb-tls-connect._tcp`. Pass that to
   `perch setup --serial`.

## Develop over Wi-Fi

After one adb install, you can work without a cable. Verified on a Galaxy with
Android 17.

1. Install the shell once over adb (USB or wireless adb): run `perch prepare`,
   then `flutter run -d perch` in your project.
2. On the laptop, start the server and leave it running:

   ```sh
   perch serve [--host <ip>] [--port <n>]
   ```

   It prints a QR code, a URL and a 6-character code.
3. On the phone, open Perch and connect: scan the QR code with the phone's
   camera (it opens Perch), or type the code in the launcher.
4. Register the Wi-Fi device (once):

   ```sh
   perch setup --wifi
   ```

5. In your project, run `flutter run -d perch-wifi`. The build syncs over Wi-Fi,
   the shell restarts into it, and hot reload (`r`) and hot restart (`R`) work.

The launcher lists your recent projects and has settings. Shake the phone for the
dev menu (Back to Perch, Restart project, Disconnect).

## Troubleshooting

**Wi-Fi mode**

- **Keep the phone unlocked with Perch in front.** Android blocks the network of
  a locked or backgrounded app.
- **Firewall prompt on the first `perch serve`.** Allow it: on macOS accept
  incoming connections, on Windows allow Windows Defender on the Private network.
- **Client isolation.** Some Wi-Fi networks (guest or public) stop devices from
  seeing each other; use another network or a hotspot.
- **"No paired phone has a Perch shell for this project's Flutter engine."** The
  installed shell must match the project's engine and native plugins. Run
  `perch prepare` and `flutter run -d perch` once over adb, then open Perch again.
- **Several network adapters.** If the QR code carries the wrong address, pass
  the right one: `perch serve --host <ip>`.
- **Security.** While a session runs, the Dart VM service URL is reachable on the
  LAN. Use trusted networks only.

**General**

- **`flutter run` waits forever after an error.** If the install hook fails,
  the Flutter tool keeps waiting. Read the error above, press `q`, then run
  `perch doctor`.
- **`INSTALL_FAILED_UPDATE_INCOMPATIBLE`.** The project shell found your
  installed debug app signed with a different key. Perch never uninstalls your
  app (that erases its data); run `adb uninstall <package>` yourself, then retry.
- **JDK errors on older Flutter.** Install a JDK 17 and set `PERCH_JAVA_HOME`
  (or pass `--java-home` to `perch prepare` / `perch shell build`). Auto-detect
  uses `JAVA_HOME_17*`, macOS `java_home`, standard install locations and
  Android Studio's JBR.
- **Two adb versions.** `perch doctor` shows which adb perch uses and warns when
  it differs from the one on your `PATH`. A mismatch makes adb restart its
  server; align them (perch looks at `ANDROID_HOME`, `ANDROID_SDK_ROOT`, the OS
  default SDK, then `PATH`).
- **Blank screen or crash after an upgrade.** Run `perch android uninstall` (or
  clear the shell's app data).
- **Build cache.** Shells are cached in `~/.perch/shells` (Windows:
  `%USERPROFILE%\.perch\shells`). It is safe to delete.
- **Windows path length.** Enable long paths if a build fails on path length.

## Limitations

- Android only; iOS isn't supported yet.
- Plugins that need Play Store services (`in_app_purchase`, Play Integrity), v1
  embedding, Play Store deferred components, a custom `FlutterInjector`,
  FlutterEngines created in `Application.onCreate`, and pub workspaces aren't
  supported.
- Switching between projects on different Flutter versions reinstalls the shell.
- Device runs are verified on macOS; Linux and Windows are covered by tests and
  CI builds.
