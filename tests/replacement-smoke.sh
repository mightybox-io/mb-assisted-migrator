#!/usr/bin/env bash
set -euo pipefail
umask 077 # Match the real restore's private-state defaults.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/mb-replacement-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/target/wp-content/plugins/old" "$T/target/wp-content/uploads" "$T/source/plugins/new" "$T/source/uploads" "$T/managed"
printf old > "$T/target/wp-content/plugins/old/plugin.php"
printf original > "$T/target/wp-content/uploads/shared.txt"
printf provider > "$T/managed/plugin.php"
ln -s "$T/managed" "$T/target/wp-content/plugins/managed"
printf replacement > "$T/source/uploads/shared.txt"
printf new > "$T/source/plugins/new/plugin.php"
printf first-database > "$T/database"
export REPLACEMENT_TEST_ROOT="$T"
cat > "$T/bin/wp" <<'WP'
#!/usr/bin/env bash
set -eu
while [[ "${1:-}" == --* ]]; do shift; done
[[ "$1" == db ]]; shift
case "$1" in
  export) [[ ! -f "$REPLACEMENT_TEST_ROOT/export-fails" ]] || exit 1; cp "$REPLACEMENT_TEST_ROOT/database" "$2" ;;
  import)
    if [[ -e "$REPLACEMENT_TEST_ROOT/import-silent-error" ]]; then
      printf "ERROR 1054 (42S22): controlled recovery import failure\n" >&2
      printf "Success: Imported database.\n"; exit 0
    fi
    cp "$2" "$REPLACEMENT_TEST_ROOT/database" ;;
  reset) printf reset >> "$REPLACEMENT_TEST_ROOT/resets"; : > "$REPLACEMENT_TEST_ROOT/database" ;;
  *) exit 1 ;;
esac
WP
chmod +x "$T/bin/wp"
export PATH="$T/bin:$PATH"
# Standard hosting owns these writable category roots. Replacement must not
# strip their sticky/group permissions even when this test user owns them.
mkdir -p "$T/target/wp-content/themes"
chmod 1775 "$T/target/wp-content/plugins" "$T/target/wp-content/themes"
source "$ROOT_DIR/lib/util.sh"
source "$ROOT_DIR/lib/rollback.sh"
source "$ROOT_DIR/lib/wp-cli.sh"
source "$ROOT_DIR/lib/replacement.sh"
is_platform_plugin_excluded() { return 1; }
ROLLBACK_DIR="$T/snapshot-one"
rollback_prepare "$T/target"
replacement_prepare "$T/target"
replacement_copy_content "$T/source" "$T/target/wp-content"
# shellcheck disable=SC2016 # PHP variables must remain literal.
php -r 'foreach (array_slice($argv, 1) as $p) if ((fileperms($p) & 07777) !== 01775) exit(1);' \
  "$T/target/wp-content/plugins" "$T/target/wp-content/themes"
# shellcheck disable=SC2016
php -r 'if ((fileperms($argv[1]) & 0777) !== 0644) exit(1);' "$T/target/wp-content/plugins/new/plugin.php"
test "$(umask)" = 0077
# shellcheck disable=SC2016
php -r 'if ((fileperms($argv[1]) & 0777) !== 0600) exit(1);' "$ROLLBACK_DIR/database-before.sql"
test ! -e "$T/target/wp-content/plugins/old/plugin.php"
test -L "$T/target/wp-content/plugins/managed"
test "$(cat "$T/managed/plugin.php")" = provider
printf partially-imported > "$T/database"
replacement_rollback "$T/target" "$ROLLBACK_DIR"
test "$(cat "$T/database")" = first-database
test "$(cat "$T/target/wp-content/uploads/shared.txt")" = original
test ! -e "$T/target/wp-content/plugins/new"
test -f "$T/target/wp-content/plugins/old/plugin.php"
test ! -e "$T/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"

# A later run must recover its immediate predecessor, not snapshot one.
printf second-database > "$T/database"
printf second-content > "$T/target/wp-content/uploads/shared.txt"
ROLLBACK_DIR="$T/snapshot-two"
rollback_prepare "$T/target"
replacement_prepare "$T/target"
replacement_copy_content "$T/source" "$T/target/wp-content"
printf broken-second-import > "$T/database"
replacement_rollback "$T/target" "$ROLLBACK_DIR"
test "$(cat "$T/database")" = second-database
test "$(cat "$T/target/wp-content/uploads/shared.txt")" = second-content

# A zero-exit SQL error cannot mark recovery complete or release the hold.
ROLLBACK_DIR="$T/snapshot-import-error"
rollback_prepare "$T/target"
replacement_prepare "$T/target"
touch "$T/import-silent-error"
if (replacement_rollback "$T/target" "$ROLLBACK_DIR") > "$T/recovery-error.log" 2>&1; then
  echo 'Recovery accepted a zero-exit SQL error' >&2; exit 1
fi
test ! -e "$ROLLBACK_DIR/restored"
test -f "$T/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
test -f "$ROLLBACK_DIR/database-before.sql"
rm "$T/import-silent-error"
replacement_rollback "$T/target" "$ROLLBACK_DIR"
test "$(cat "$T/database")" = second-database
test ! -e "$T/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"

# Snapshot corruption must fail before resetting or importing a database.
ROLLBACK_DIR="$T/snapshot-three"
rollback_prepare "$T/target"
replacement_prepare "$T/target"
printf damaged > "$ROLLBACK_DIR/full-content/uploads/shared.txt"
before="$(cat "$T/resets")"
if (replacement_rollback "$T/target" "$ROLLBACK_DIR") > "$T/tamper.log" 2>&1; then
  echo 'Corrupt replacement snapshot was accepted' >&2; exit 1
fi
test "$(cat "$T/resets")" = "$before"
test "$(cat "$T/database")" = second-database
rm "$T/target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"

# Failed DB capture cannot authorize file replacement or a rollback.
touch "$T/export-fails"
ROLLBACK_DIR="$T/snapshot-four"
rollback_prepare "$T/target"
if (set -e; replacement_prepare "$T/target") > "$T/export.log" 2>&1; then
  echo 'Failed database snapshot was accepted' >&2; exit 1
fi
test ! -e "$ROLLBACK_DIR/snapshot-ready"
test "$(cat "$T/target/wp-content/uploads/shared.txt")" = second-content
# Sparse files must be budgeted by logical size, not allocated disk blocks.
mkdir -p "$T/sparse-target/wp-content/uploads"
# shellcheck disable=SC2016 # PHP variables must remain literal.
php -r '$f=fopen($argv[1], "w"); ftruncate($f, 1073741824); fclose($f);' "$T/sparse-target/wp-content/uploads/large.bin"
ROLLBACK_DIR="$T/sparse-snapshot"
rollback_prepare "$T/sparse-target"
if (replacement_prepare "$T/sparse-target") > "$T/sparse.log" 2>&1; then
  echo 'Oversized sparse content was accepted' >&2; exit 1
fi
grep -q 'bounded capacity budget' "$T/sparse.log"
test ! -e "$T/sparse-target/wp-content/mu-plugins/mb-migrator-replacement-hold.php"
printf 'replacement snapshot and recovery smoke passed (simulated database)\n'
