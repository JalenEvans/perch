# Perch

Perch is an open-source, Expo Go-style wireless dev client for Flutter. It
starts with the **Perch Dev Client**, a prebuilt shell app that loads your
Flutter code over the network using JIT on Android and iOS, so you can iterate
on a device without a cable or a native rebuild.

> **Status:** early skeleton. Nothing here is functional yet.

## Layout

| Path | Purpose |
|------|---------|
| `packages/perch_protocol` | Wire protocol shared by the CLI and the shell |
| `packages/perch_cli` | The `perch` command-line tool |
| `apps/perch_shell` | The Perch Dev Client app (Flutter) |
| `tool/check.sh` | Format, analyze and test against a given Flutter SDK version |

This is a monorepo of **standalone packages**, deliberately not a pub workspace
(workspaces need Dart 3.6+, and our floor is Dart 3.0). Lockfiles are not
committed.

## Supported range

- Flutter 3.10+ (Dart 3.0+)
- Android 11 (API 30)+
- iOS 15+

## Development

Requires [FVM](https://fvm.app). Each package must pass on Flutter 3.10.6,
3.29.3 and 3.50.0:

```sh
fvm install 3.10.6
tool/check.sh 3.10.6
```

## License

BSD 3-Clause. See [LICENSE](LICENSE).
