#!/usr/bin/env bash
# Read-only compatibility check: can this destination be saved before a migration
# changes it? Applies replacement_prepare's own limits and prints one word.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
target="$1"
# shellcheck source=lib/util.sh
source "$ROOT_DIR/lib/util.sh"
# shellcheck source=lib/wp-cli.sh
source "$ROOT_DIR/lib/wp-cli.sh"
# shellcheck source=lib/replacement.sh
source "$ROOT_DIR/lib/replacement.sh"
command -v flock >/dev/null 2>&1 || { printf no_lock; exit 0; }
replacement_unheld "$target" || { printf held; exit 0; }
content_kb="$(replacement_content_kb "$target/wp-content")"
if ! replacement_content_fits "$content_kb" "$(replacement_free_kb "$target")"; then
  if [[ "$content_kb" -lt "$replacement_snapshot_limit_kb" ]]; then printf no_space; else printf too_large; fi
  exit 0
fi
database_bytes="$(wp_in_root "$target" --skip-plugins --skip-themes db export - --skip-comments --skip-dump-date --order-by-primary --hex-blob | wc -c)"
replacement_total_fits "$content_kb" "$database_bytes" || { printf too_large; exit 0; }
printf ready
