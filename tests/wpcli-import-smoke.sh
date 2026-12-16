#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/lib/util.sh"
source "$ROOT_DIR/lib/wp-cli.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir "$T/bin" "$T/site"
printf 'SELECT 1;\n' > "$T/import.sql"
cat > "$T/bin/wp" <<'WP'
#!/usr/bin/env bash
printf '%b\n' "${IMPORT_OUTPUT:-Success: Imported database.}"
printf '%b\n' "${IMPORT_STDERR:-}" >&2
exit "${IMPORT_EXIT:-0}"
WP
chmod +x "$T/bin/wp"
export PATH="$T/bin:$PATH"
wpcli_import_checked "$T/site" "$T/import.sql"
for diagnostic in 'ERROR 1054 (42S22): private SQL' 'Error: private credentials' '\033[31mERROR 1064 (42000) at line 3: bad SQL\033[0m'; do
  export IMPORT_STDERR="$diagnostic" IMPORT_OUTPUT='Success: Imported database.'
  if wpcli_import_checked "$T/site" "$T/import.sql" > "$T/output" 2>&1; then
    echo 'Accepted SQL error with zero exit' >&2; exit 1
  fi
  test ! -s "$T/output"
done
unset IMPORT_STDERR
export IMPORT_OUTPUT='ERROR 1064 (42000): stdout error'
if wpcli_import_checked "$T/site" "$T/import.sql"; then exit 1; fi
export IMPORT_OUTPUT='Success: Imported database.' IMPORT_EXIT=7
if wpcli_import_checked "$T/site" "$T/import.sql"; then exit 1; fi
export IMPORT_EXIT=0 IMPORT_STDERR='ERROR 1054 (42S22): SQL failure'
native_db_import() { touch "$T/native-retried"; }
for method in wp-cli auto; do
  if (TARGET_DB_METHOD="$method"; wpcli_import_db "$T/site" "$T/import.sql" 1 1) > "$T/failure" 2>&1; then
    echo 'Import accepted SQL error' >&2; exit 1
  fi
  test -f "$T/import.sql"
  test ! -e "$T/native-retried"
  ! grep -q 'Imported database from' "$T/failure"
done
unset IMPORT_STDERR
TARGET_DB_METHOD=wp-cli wpcli_import_db "$T/site" "$T/import.sql" 1 1
test ! -e "$T/import.sql"
echo 'Strict WP-CLI import checks passed.'
