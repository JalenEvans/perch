# perch_loader

The Perch loader: the files perch injects into a copy of your app's `src/debug`
source set to build the project shell. It is not a standalone app or package, and
all of it is debug-only.

- **All apps** get the adb loader, in Java: `PerchProvider`,
  `PerchFlutterActivity` and `PerchFlutterFragmentActivity`. Java-only apps get
  nothing more.
- **Kotlin apps** also get the Wi-Fi loader: `PerchProjectWifi.kt` (boot and
  session), `PerchConnectActivity.kt` (pairing), `PerchDevMenuSheet.kt` (the
  shake menu), the menu's resources from `res/`, and the shell's `wifi/` Kotlin
  from `apps/perch_shell`.

The provider runs in the app's main process for every start, including
background starts (broadcasts, WorkManager). There it initializes `FlutterLoader`
and may copy the kernel on the main thread, which is fine for a debug tool.
Engine flags from the launch intent aren't applied in the project shell.

## Shake menu

Shaking opens it only while the app is running a project over Wi-Fi, as in the
generic shell. That includes a phone whose pairing is gone, so it can still get
back to the app's own build. The app's own build and an adb-pushed build don't
react to shakes.

It mirrors the generic shell's menu (`apps/perch_shell`); keep the two looking
the same. The resources are written to the copy's `src/debug/res/`. Every
resource file and name must start with `perch_`, and the Kotlin code looks them
up by name (no `R`).

## Embedding

The loader is embedded into the CLI by
`packages/perch_cli/tool/embed_loader.dart`. After editing it, or the shell's
`wifi/` Kotlin, regenerate:

```sh
cd packages/perch_cli && dart run tool/embed_loader.dart
```

`tool/check.dart` fails if the embedded copy is stale.
