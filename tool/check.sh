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
# Format policy: the format check runs ONLY when the SDK's Dart is >= 3.7 and
# is skipped on older SDKs. The reason is formatter drift between SDK versions
# (we format with the current toolchain, so older formatters would disagree).
# It is NOT a style-version issue: the packages' language version (sdk
# >=3.0.0) keeps the short style even on Flutter 3.50.
#
# FVM_CACHE_PATH: root of the FVM cache (default: $HOME/fvm). On Windows FVM
# uses %LOCALAPPDATA%\fvm, so set FVM_CACHE_PATH there.
#
# Scope: this script does NOT build native code (no APK/iOS builds); it only
# runs pub get, format, analyze and Dart/Flutter tests.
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

if ! DART_OUTPUT="$("$DART" --version 2>&1)"; then
  echo "error: '$DART --version' failed:" >&2
  echo "$DART_OUTPUT" >&2
  exit 1
fi
DART_VERSION="$(printf '%s\n' "$DART_OUTPUT" | sed -nE 's/.*Dart SDK version: ([0-9]+\.[0-9]+).*/\1/p' | head -n1)"
if [[ -z "$DART_VERSION" ]]; then
  echo "error: could not parse Dart version from: $DART_OUTPUT" >&2
  exit 1
fi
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

  if [[ "$rel" == "packages/perch_cli" ]]; then
    step "$rel" "embedded shell template is up to date"
    "$DART" run tool/embed_shell.dart --check
    step "$rel" "embedded loader template is up to date"
    "$DART" run tool/embed_loader.dart --check
  fi

  if (( CHECK_FORMAT )); then
    step "$rel" "dart format"
    "$DART" format --output=none --set-exit-if-changed .
  else
    step "$rel" "dart format (skipped: Dart $DART_VERSION < 3.7)"
  fi

  if grep -Eq '^[[:space:]]+sdk:[[:space:]]*flutter([[:space:]]|$)' pubspec.yaml; then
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
