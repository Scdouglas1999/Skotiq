#!/usr/bin/env bash
# Runs the Dart build hooks of the packages whose tests open SQLite, online, so
# their `.dart_tool` holds the libsqlite3 the sqlite3 package's hook downloads.
# Tests of these packages can then run without network access (for example
# inside `unshare -rn`). Run it once per checkout, and again after the sqlite3
# version in a lock file changes.
#
# Each package runs one test file filtered to a test name that does not exist,
# which builds the hooks and runs no test.
#
# usage: scripts/prime_native_assets.sh [package-dir...]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
packages=("$@")
if [ ${#packages[@]} -eq 0 ]; then
  packages=(apps/desktop packages/skotiq_updater apps/mobile_e2e)
fi

failed=0
for package in "${packages[@]}"; do
  dir="$root/$package"
  test_file="$(find "$dir/test" -name '*_test.dart' -type f 2>/dev/null | LC_ALL=C sort | head -n 1)"
  if [ -z "$test_file" ]; then
    echo "$package: no test file to build the hooks with" >&2
    failed=1
    continue
  fi
  echo "$package: building hooks"
  set +e
  output="$(cd "$dir" && flutter test --no-pub --plain-name __prime__ "${test_file#"$dir/"}" 2>&1)"
  rc=$?
  set -e
  # A filter that matches no test exits non-zero; the build is what counts.
  if find "$dir/.dart_tool" -name 'libsqlite3*' -type f 2>/dev/null | grep -q .; then
    echo "$package: libsqlite3 ready"
  else
    echo "$package: the hooks produced no libsqlite3 (flutter test exited $rc)" >&2
    echo "$output" | tail -n 20 >&2
    failed=1
  fi
done
exit "$failed"
