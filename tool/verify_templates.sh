#!/usr/bin/env bash
# Usage: tool/verify_templates.sh [<flutter-version>...]
#
# Checks that the CLI's Gradle/manifest patches apply to what each Flutter SDK's
# `flutter create` generates (no Gradle build). Defaults to every SDK under
# ${FVM_CACHE_PATH:-$HOME/fvm}/versions. Not part of check.sh: it needs the
# SDKs installed and is slow.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSIONS_DIR="${FVM_CACHE_PATH:-$HOME/fvm}/versions"

sdks=()
if [[ $# -gt 0 ]]; then
  for v in "$@"; do
    if [[ ! -x "$VERSIONS_DIR/$v/bin/flutter" ]]; then
      echo "Flutter $v not found at $VERSIONS_DIR/$v. Run: fvm install $v" >&2
      exit 1
    fi
    sdks+=("$VERSIONS_DIR/$v")
  done
else
  for d in "$VERSIONS_DIR"/*/; do
    [[ -x "${d}bin/flutter" ]] && sdks+=("${d%/}")
  done
fi

if [[ ${#sdks[@]} -eq 0 ]]; then
  echo "No Flutter SDKs found under $VERSIONS_DIR" >&2
  exit 1
fi

# Run the verifier with the first SDK's dart; it drives every SDK's flutter.
cd "$ROOT/packages/perch_cli"
"${sdks[0]}/bin/dart" run tool/verify_templates.dart "${sdks[@]}"
