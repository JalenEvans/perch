# perch_shell

The Perch Dev Client: the app the phone runs. Currently a placeholder that
shows a "Waiting for connection" screen.

- App id: `dev.perch.shell`
- Display name: Perch
- Android minSdk 30, iOS 15.0 (iOS isn't supported yet)
- Built per Flutter SDK by the CLI (`perch shell build`, or automatically by
  `flutter run -d perch`) from the source here, embedded in `perch_cli`. The
  `versionName` is `<flutter-version>-perch-<engine-rev12>`, which is how Perch
  matches the installed shell to your project's SDK.

After editing this app, regenerate the embedded copy:
`cd packages/perch_cli && dart run tool/embed_shell.dart`.

## Run

Normally you don't build it by hand; see "Try it" in the root README. To run
the shell on its own, from this directory:

```sh
flutter run
```

## Test

From the repo root:

```sh
tool/check.sh <flutter-version>
```
