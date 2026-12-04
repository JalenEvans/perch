# perch_cli

The `perch` command-line tool. Perch is an open-source, Expo Go-style wireless
dev client for Flutter: it registers a Flutter custom device so you can run
`flutter run -d perch` on an Android device or emulator, with hot reload and hot
restart and no native rebuild per change. Perch builds a small shell app with
your project's own Flutter SDK, installs it over adb and pushes your code to it.

## Install

```sh
dart pub global activate perch_cli
```

Or download a prebuilt binary from
[GitHub Releases](https://github.com/JalenEvans/perch/releases). See the
[getting started guide](https://github.com/JalenEvans/perch/blob/main/docs/getting-started.md)
for details, including the macOS and Windows first-run warnings.

## Quick start

```sh
perch doctor            # check your environment, with fix hints
perch setup             # register the Perch device with Flutter (once)
flutter run -d perch    # in your Flutter project
```

Optionally run `perch prepare` in your project first to build the shell with live
progress.

## Requirements

- Flutter 3.10 or newer
- An Android 11 (API 30)+ device or emulator, and `adb`
- JDK 17, only for older Flutter versions (Gradle below 8.4); perch finds one
  automatically

Android only for now; iOS isn't supported yet.

## Links

- [Repository](https://github.com/JalenEvans/perch)
- [Issues](https://github.com/JalenEvans/perch/issues)
- [Changelog](https://github.com/JalenEvans/perch/blob/main/CHANGELOG.md)

## License

BSD 3-Clause.
