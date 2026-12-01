#!/usr/bin/env bash
# Usage: tool/check.sh <flutter-version>   (e.g. tool/check.sh 3.10.6)
#
# Runs pub get, format check, analyze and tests for every package that exists.
# Install the SDK first with `fvm install <version>`.
#
# SDK selection: `fvm spawn <v>` only forwards *flutter* subcommands (there is
# no way to run `dart` through it), so we resolve the FVM-cached SDK directory
# (${FVM_CACHE_PATH:-$HOME/fvm}/versions/<v>) and call its bin/flutter and
# bin/dart directly. Nothing is pinned in the repo (no .fvmrc).
#
# Format policy: Dart 3.7 introduced the "tall" style, so formatting differs
# between SDKs. The format check runs ONLY when the SDK's Dart is >= 3.7
# (we format with the current toolchain); it is skipped on older SDKs.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <flutter-version>" >&2
  exit 64
fi

VERSION="$1"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK="${FVM_CACHE_PATH:-$HOME/fvm}/versions/$VERSION"
FLUTTER="$SDK/bin/flutter"
DART="$SDK/bin/dart"

if [[ ! -x "$FLUTTER" ]]; then
  echo "Flutter $VERSION not found at $SDK. Run: fvm install $VERSION" >&2
  exit 1
fi

DART_VERSION="$("$DART" --version 2>&1 | sed -E 's/.*version: ([0-9]+\.[0-9]+).*/\1/')"
DART_MAJOR="${DART_VERSION%%.*}"
DART_MINOR="${DART_VERSION##*.}"
if (( DART_MAJOR > 3 || (DART_MAJOR == 3 && DART_MINOR >= 7) )); then
  CHECK_FORMAT=1
else
  CHECK_FORMAT=0
fi

step() { printf '\n--- [%s] %s ---\n' "$1" "$2"; }

echo "Flutter $VERSION (Dart $DART_VERSION)"

for rel in packages/perch_protocol packages/perch_cli apps/perch_shell; do
  dir="$ROOT/$rel"
  [[ -d "$dir" ]] || continue
  cd "$dir"

  echo
  echo "=================================================="
  echo "== $rel  (Flutter $VERSION)"
  echo "=================================================="

  step "$rel" "flutter pub get"
  "$FLUTTER" pub get

  if (( CHECK_FORMAT )); then
    step "$rel" "dart format"
    "$DART" format --output=none --set-exit-if-changed .
  else
    step "$rel" "dart format (skipped: Dart $DART_VERSION < 3.7)"
  fi

  if grep -q '^  flutter:' pubspec.yaml; then
    step "$rel" "flutter analyze"
    "$FLUTTER" analyze --fatal-infos
    if [[ -d test ]] && [[ -n "$(find test -name '*_test.dart' -print -quit)" ]]; then
      step "$rel" "flutter test"
      "$FLUTTER" test
    else
      step "$rel" "flutter test (skipped: no *_test.dart files)"
    fi
  else
    step "$rel" "dart analyze"
    "$DART" analyze --fatal-infos
    if [[ -d test ]] && [[ -n "$(find test -name '*_test.dart' -print -quit)" ]]; then
      step "$rel" "dart test"
      "$DART" test
    else
      step "$rel" "dart test (skipped: no *_test.dart files)"
    fi
  fi
done

echo
echo "All checks passed on Flutter $VERSION."
