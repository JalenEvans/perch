# Contributing

## Dev setup

Install [FVM](https://fvm.app) and the Flutter versions the project supports:

```sh
fvm install 3.10.6
fvm install 3.29.3
fvm install 3.50.0
(cd tool && dart pub get)   # once
```

Run the checks (pub get, analyze, tests, and a format check on Dart 3.7+) for
each version:

```sh
dart run tool/check.dart <flutter-version> [--sdk <dir>]
```

Also useful:

- `dart run tool/verify_templates.dart [version...]` checks the shell's native
  patches against each installed SDK.
- After editing `apps/perch_shell` or `apps/perch_loader`, regenerate the
  embedded copies in `packages/perch_cli`
  (`dart run tool/embed_shell.dart` / `dart run tool/embed_loader.dart`);
  `check.dart` fails if they're stale.

The packages are standalone (not a pub workspace) and lockfiles aren't
committed. See the [README](README.md#development) for details.

## Tests

Write the test first (TDD): a failing test that captures the behavior, then the
smallest change that passes. New behavior and bug fixes need tests.

## Pull requests

PRs run CI on macOS, Linux and Windows across Flutter 3.10.6, 3.29.3 and
3.50.0. Keep changes small and focused, and make sure the checks pass locally
first.

## Releases

Pushing a tag `v<version>` runs `.github/workflows/release.yml`: it builds the
five `perch` archives and creates a draft GitHub release (publish it by hand).
The `macos-x64` archive is built on `macos-15-intel`, GitHub's last Intel macOS
image. When GitHub retires it (announced for August 2027), drop that build and
its asset (`assetNames` in `tool/lib/perch_tool.dart`, which also pins the
asset list and `SHA256SUMS`). The `linux-arm64` build needs a public
repository, because the ARM runner is free only there.
