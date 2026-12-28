#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"

for command in bash git php shellcheck; do
  if ! command -v "$command" >/dev/null 2>&1; then
    printf 'Required validation tool is unavailable: %s\n' "$command" >&2
    exit 2
  fi
done

printf 'bash: %s\n' "${BASH_VERSION}"
printf 'php: %s\n' "$(php -r 'echo PHP_VERSION;')"
printf 'shellcheck: %s\n' "$(shellcheck --version | awk '/^version:/ { print $2 }')"

mapfile -t shell_files < <(
  git ls-files '*.sh' 'bin/*' 'remote-run.sh' |
    while IFS= read -r file; do
      if [[ "$file" == *.sh ]] || head -n 1 "$file" | grep -q '^#!.*\(ba\)\?sh'; then
        printf '%s\n' "$file"
      fi
    done
)

if ((${#shell_files[@]} == 0)); then
  printf 'No shell files were discovered.\n' >&2
  exit 1
fi

printf 'Checking Bash syntax in %d files...\n' "${#shell_files[@]}"
bash -n "${shell_files[@]}"

printf 'Checking PHP helper syntax...\n'
php -l lib/database-prefix.php
php tests/database-prefix-smoke.php
php -l lib/migration-safety.php
php -l lib/wpengine-zip.php
php -l lib/provider-zip-layout.php
php -l lib/rocket-archive.php
php tests/rocket-archive-smoke.php
php -l lib/xcloud-archive.php
php tests/xcloud-archive-smoke.php
php -l lib/gridpane-archive.php
php tests/gridpane-archive-smoke.php
php -l lib/archive-file-policy.php
php -l lib/archive-content.php
php -l lib/archive-content-export.php
php -l lib/archive-normalization.php
php -l lib/replacement-hold.php
php -l lib/replacement-files.php

printf 'Running ShellCheck...\n'
shellcheck -x -S warning "${shell_files[@]}"

smoke_suites=(
  tests/wpcli-import-smoke.sh
  tests/database-prefix-package.sh
  tests/replacement-smoke.sh
  tests/archive-evidence-smoke.sh
  tests/archive-content-stream-smoke.sh
  tests/archive-file-policy-smoke.sh
  tests/archive-relay-smoke.sh
  tests/smoke.sh
  tests/large-site-smoke.sh
  tests/live-smoke.sh
  tests/managed-shell-smoke.sh
  tests/native-db-smoke.sh
  tests/package-smoke.sh
  tests/portability-smoke.sh
  tests/push-smoke.sh
  tests/relay-smoke.sh
  tests/release-smoke.sh
  tests/security-smoke.sh
)

for suite in "${smoke_suites[@]}"; do
  printf 'Running %s...\n' "$suite"
  bash "$suite"
done

RELAY_SOURCE_PREFIX=ymwe_ bash tests/relay-smoke.sh
RELAY_TEST_PROFILE=kinsta-v1 bash tests/relay-smoke.sh
RELAY_TEST_PROFILE=rocket-net-v1 bash tests/relay-smoke.sh
RELAY_TEST_PROFILE=xcloud-v1 bash tests/relay-smoke.sh
ARCHIVE_TEST_PROVIDER=kinsta bash tests/archive-relay-smoke.sh
ARCHIVE_TEST_PROVIDER=rocket bash tests/archive-relay-smoke.sh
ARCHIVE_TEST_PROVIDER=xcloud bash tests/archive-relay-smoke.sh
ARCHIVE_TEST_PROVIDER=gridpane bash tests/archive-relay-smoke.sh

printf 'All validation checks passed.\n'
