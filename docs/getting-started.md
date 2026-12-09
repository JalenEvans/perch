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

Read [Wi-Fi security](#wi-fi-security) first: Wi-Fi mode is for trusted networks
only.

1. Install the shell once over adb (USB or wireless adb): run `perch prepare`,
   then `flutter run -d perch` in your project. Afterwards, opening Perch on the
   phone boots that adb project, not the launcher.
2. Register the Wi-Fi device (once):

   ```sh
   perch setup --wifi
   ```

   This one `perch-wifi` device serves all your projects; perch chooses the shell
   per project, so there is no `--shell` here.

3. On the laptop, start the server and leave it running:

   ```sh
   perch serve [--host <ip>] [--port <n>] [--forget-devices]
   ```

   It prints a QR code, a URL and a 6-character code.
4. Scan the QR code with the phone's camera. Perch restarts into the launcher and
   pairs. (If the launcher is already open, you can type the code instead.)
5. In your project, run `flutter run -d perch-wifi`. The build syncs over Wi-Fi,
   the shell restarts into it, and hot reload (`r`) and hot restart (`R`) work.

The launcher lists your recent projects (a project tied to a different shell
shows "Needs a different shell"; see Troubleshooting) and has settings. Once a
project runs over Wi-Fi, shake the phone for the dev menu (Back to Perch, Restart
project, Disconnect). "Back to Perch" returns to the launcher; the menu isn't
there before a Wi-Fi project is running.

The steps above are for the generic shell.

### Apps with their own native code

Apps that need the [project shell](#generic-vs-project-shell) work over Wi-Fi
too. Your own app is the client, so the Perch app isn't involved. Its Android app
module must compile Kotlin; a Java-only app is adb only, and
`flutter run -d perch-wifi` says its "Android app has no Kotlin, which the Perch
Wi-Fi loader needs".

1. Install the project shell once over adb: `perch setup --shell project`
   (add `--flavor <f>` if you use flavors), then `flutter run -d perch` with your
   defines as usual.
2. Register the Wi-Fi device (once, if you haven't): `perch setup --wifi`. For a
   flavored app, run this once inside the project:

   ```sh
   perch setup --wifi --flavor <f>
   ```

   The flavor is saved for that project in `~/.perch/projects.json`. Without a
   saved one, perch uses the pubspec's `flutter: default-flavor`, or the app's
   only flavor.
3. Start `perch serve`.
4. Run `flutter run -d perch-wifi --dart-define=KEY=value` (no `--flavor`). The
   first time, your app isn't paired yet, so this stops with instructions, but it
   registers the app with `perch serve`.
5. Scan the QR code with the phone's camera and tap **Open &lt;app&gt;** on the page.
   Tap **Connect** on the prompt; your app pairs and restarts. Use the QR code and the
   page's buttons: with both Perch and your app installed, a raw
   `perch://connect` link may make Android ask which app to open.
6. Run the same `flutter run` command again.

Dart defines are part of the synced code, so changing them needs no reinstall.
A define or flavor that changes native code does: reinstall over adb (step 1).
After reinstalling, open the app once with `perch serve` running so it learns the
new build; you don't need to pair again. When perch lists remembered phones, it
labels them with the app and shell kind.

While the app runs a Wi-Fi project, shake the phone for the dev menu (it isn't
available over adb or in the app's own build):

- Restart project
- Run the app's own build ("Start the version installed with this app")
- Disconnect

Good to know:

- Android cuts the network of background apps. If `perch serve` or `flutter run`
  says the phone has not been in touch, bring the app to the front.
- If `flutter run` stops (the app went to the background or restarted), bring the
  app to the front and run the same `flutter run -d perch-wifi` command again,
  with the same `--dart-define` flags.
- One `perch serve` serves one project at a time: the latest install wins.
- The app restarts by killing its own process. Vendor SDKs may treat that as a
  crash, or lose state they hadn't saved yet.
- Perch's code goes only into the debug build of a copy of your app. Your source
  and release builds are untouched.

### Wi-Fi security

Be clear about what this mode is: **cleartext HTTP on your local network.** The
pairing code, the session token, the manifest, your app's compiled code and the
Dart VM service URL (with its auth code) all travel unencrypted. The phone does
not verify the laptop's identity. So someone on the same network could:

- read your session, and
- impersonate `perch serve` and push code to the phone, which runs with the
  permissions Perch (or, with a project shell, your app) already has.

Also, whenever a Wi-Fi project runs, the phone's VM service listens on its Wi-Fi
address (protected by its auth code).

This matters more for your own app: pushed code runs with its data and sign-ins.
So a project app's connect link never pairs by itself. It asks "Connect &lt;app
label&gt; to perch serve?", shows the address as &lt;host&gt;:&lt;port&gt; under
"Computer", notes "Only connect to your own computer." and offers **Connect** /
**Cancel**. It only accepts servers on private LAN addresses (10.x, 172.16–31.x,
192.168.x, 169.254.x); for any other it shows "Could not connect" instead of
pairing.

What to do:

- Use trusted networks only: a home or office network you control. Never public
  or shared Wi-Fi.
- If a paired phone is lost, run `perch serve --forget-devices` to revoke every
  paired phone (they must pair again).
- On Windows, the files perch keeps rely on your user profile's default
  permissions (on macOS and Linux they are owner-only).

Server authentication is planned.

### Firewall and network

`perch serve` binds the LAN address it finds at start (port 8787 by default). On
a new IP or network, restart `perch serve` to get a new QR code. If a firewall
blocks the phone:

- macOS: accept "incoming connections" when prompted.
- Windows: allow Windows Defender on the Private network.
- Linux: `sudo ufw allow 8787/tcp`, or
  `sudo firewall-cmd --add-port=8787/tcp` (add `--permanent` to keep it).

## Troubleshooting

**Wi-Fi mode**

- **Keep the phone unlocked with Perch (or your app) in front.** Android blocks
  the network of a locked or backgrounded app.
- **Phone can't reach the laptop.** See [Firewall and network](#firewall-and-network).
- **Client isolation.** Some Wi-Fi networks (guest or public) stop devices from
  seeing each other; use another network or a hotspot.
- **"Needs a different shell" badge, or "No paired phone has a Perch shell for
  this project's Flutter engine."** A project is tied to the generic shell built
  for its engine and native plugins. Run `perch prepare` and
  `flutter run -d perch` once over adb from that project, then open Perch again
  (no new pairing needed).
- **Several network adapters.** If the QR code carries the wrong address, pass
  the right one: `perch serve --host <ip>`.
- **Security.** See [Wi-Fi security](#wi-fi-security): trusted networks only.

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
