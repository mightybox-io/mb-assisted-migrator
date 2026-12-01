#!/usr/bin/env bash
# Run only in a disposable container, never against an existing site/database.
set -euo pipefail
[[ "${MB_REPLACEMENT_DISPOSABLE_LAB:-}" == yes ]] || { echo 'Disposable lab required' >&2; exit 1; }
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d /tmp/mb-real-recovery.XXXXXX)"
export WP_CLI_ALLOW_ROOT=1
mkdir -p /run/mysqld
mariadb-install-db --no-defaults --datadir="$T/database" --auth-root-authentication-method=normal --user=root > "$T/database-init.log" 2>&1
mariadbd --no-defaults --datadir="$T/database" --socket=/run/mysqld/mysqld.sock --pid-file="$T/database.pid" --user=root --skip-networking > "$T/database.log" 2>&1 &
for attempt in {1..30}; do
  if mariadb-admin ping --silent >/dev/null 2>&1; then break; fi
  sleep 1
done
mariadb-admin ping --silent >/dev/null
mariadb -e 'CREATE DATABASE mb_replacement_test;'
mkdir -p "$T/target" "$T/source/plugins/new" "$T/source/uploads"
cp -a /opt/wordpress/. "$T/target/"
wp --path="$T/target" config create --dbname=mb_replacement_test --dbuser=root --dbhost=localhost:/run/mysqld/mysqld.sock --skip-check >/dev/null
wp --path="$T/target" core install --url=https://destination.example.test --title='Recovery lab' --admin_user=recoverylab --admin_password=disposable-lab-only --admin_email=lab@example.test --skip-email >/dev/null
mkdir -p "$T/target/wp-content/uploads"
printf previous-media > "$T/target/wp-content/uploads/before.txt"
printf new-media > "$T/source/uploads/new.txt"
printf '<?php // replacement fixture' > "$T/source/plugins/new/plugin.php"
source "$ROOT_DIR/lib/util.sh"
source "$ROOT_DIR/lib/rollback.sh"
source "$ROOT_DIR/lib/wp-cli.sh"
source "$ROOT_DIR/lib/replacement.sh"
is_platform_plugin_excluded() { return 1; }
for iteration in one two; do
  wp --path="$T/target" option update blogdescription "previous-$iteration" >/dev/null
  printf 'media-%s' "$iteration" > "$T/target/wp-content/uploads/before.txt"
  ROLLBACK_DIR="$T/snapshot-$iteration"
  rollback_prepare "$T/target"
  replacement_prepare "$T/target"
  replacement_copy_content "$T/source" "$T/target/wp-content"
  wp --path="$T/target" db reset --yes >/dev/null
  # Leave a real partially restored database, then force a missing-file failure.
  wp --path="$T/target" db query 'CREATE TABLE damaged (id INT)' >/dev/null
  if wp --path="$T/target" db import "$T/failure.sql" > "$T/import.log" 2>&1; then
    echo 'Expected real partial import failure' >&2; exit 1
  fi
  remote="$T/remote-$iteration"
  mkdir -p "$remote/runner" "$remote/archive"
  cp -a "$ROOT_DIR/lib" "$remote/runner/"
  printf fixture > "$remote/archive/backup.zip"
  archive_sha="$(sha256sum "$remote/archive/backup.zip" | awk '{print $1}')"
  helpers="$(cat "$ROOT_DIR/lib/replacement.sh" "$ROOT_DIR/lib/replacement-files.php" "$ROOT_DIR/lib/replacement-hold.php" "$ROOT_DIR/lib/wp-cli.sh" "$ROOT_DIR/lib/util.sh" | sha256sum | awk '{print $1}')"
  for recovery_attempt in first replay; do
    if [[ "$recovery_attempt" == replay ]]; then
      cp "$ROOT_DIR/lib/replacement-hold.php" "$T/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
    fi
    [[ "$(bash "$ROOT_DIR/lib/remote-archive-recovery.sh" "$remote" "$T/target" "$archive_sha" "$ROLLBACK_DIR" https://destination.example.test "$helpers")" == recovered ]]
  done
  [[ "$(wp --path="$T/target" option get blogdescription)" == "previous-$iteration" ]]
  [[ "$(cat "$T/target/wp-content/uploads/before.txt")" == "media-$iteration" ]]
  [[ ! -e "$T/target/wp-content/uploads/new.txt" ]]
  [[ ! -e "$T/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php" ]]
  [[ -z "$(wp --path="$T/target" db query 'SHOW TABLES LIKE "damaged"' --skip-column-names)" ]]
done
printf 'Real MariaDB/WordPress recovery passed for two successive snapshots after partial imports.\n'
